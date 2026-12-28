require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class Persistidor
      def procesar(propuesta:, usuario_creador_id:, comentario: nil)
        identidad = identidad_propuesta(propuesta)
        clave = IdentidadEvento.clave(**identidad)
        fingerprint = IdentidadEvento.fingerprint(propuesta)

        unless proposal_value(propuesta, :idempotency_key) == clave && proposal_value(propuesta, :fingerprint) == fingerprint
          raise ConflictoIdempotenciaError, 'La propuesta no coincide con su clave idempotente o fingerprint.'
        end
        validar_balance_propuesta!(propuesta)

        ActiveRecord::Base.transaction(requires_new: true) do
          AdvisoryLock.acquire!("contabilizacion-automatica:#{clave}")
          evento = ContabilizacionAutomatica.lock.find_by(idempotency_key: clave)
          verificar_fingerprint!(evento, fingerprint) if evento

          if evento&.procesada_historicamente?
            asiento_existente = evento.cabeza_asiento_contable
            raise ErrorPersistencia, 'La contabilización figura como procesada pero no tiene asiento vinculado.' unless asiento_existente
            asiento_existente
          else
            evento ||= crear_evento!(propuesta, identidad, clave, fingerprint)
            evento.estado = 'procesando'
            evento.intentos += 1
            evento.ultimo_intento_at = Time.current
            evento.ultimo_error = nil
            evento.save!

            periodo = obtener_periodo_abierto!(proposal_value(propuesta, :fecha))
            asiento = construir_asiento!(propuesta, periodo, usuario_creador_id, comentario)

            marcar_procesado!(evento, asiento)
            asiento
          end
        end
      rescue ConflictoIdempotenciaError
        raise
      rescue StandardError => error
        registrar_fallo(propuesta, identidad, clave, fingerprint, error) if identidad && clave && fingerprint
        raise
      end

      private

      def identidad_propuesta(propuesta)
        evento_key = proposal_value(propuesta, :evento_key)
        origen_type = proposal_value(propuesta, :origen_type)
        origen_id = proposal_value(propuesta, :origen_id)
        revision = IdentidadEvento.revision_entero!(proposal_value(propuesta, :revision))
        raise ArgumentError, 'evento_key, origen_type y origen_id son obligatorios.' if evento_key.blank? || origen_type.blank? || origen_id.blank?

        { evento_key: evento_key, origen_type: origen_type, origen_id: origen_id, revision: revision }
      end

      def crear_evento!(propuesta, identidad, clave, fingerprint)
        ContabilizacionAutomatica.create!(
          idempotency_key: clave,
          evento_key: identidad[:evento_key],
          origen_type: identidad[:origen_type],
          origen_id: identidad[:origen_id],
          revision: identidad[:revision],
          fingerprint: fingerprint,
          plantilla_key: proposal_value(propuesta, :plantilla_key),
          plantilla_version: proposal_value(propuesta, :plantilla_version),
          fecha: proposal_value(propuesta, :fecha),
          estado: 'pendiente'
        )
      end

      def verificar_fingerprint!(evento, fingerprint)
        return if evento.fingerprint == fingerprint
        raise ConflictoIdempotenciaError, 'La misma clave de idempotencia ya fue usada con un payload diferente.'
      end

      def obtener_periodo_abierto!(fecha)
        PeriodoFiscal.with_open_period_for!(fecha)
      rescue PeriodoFiscal::PeriodoCerradoError => error
        raise PeriodoCerradoError, error.message
      end

      def construir_asiento!(propuesta, periodo, usuario_creador_id, comentario)
        fecha = proposal_value(propuesta, :fecha).to_date
        asiento = CabezaAsientoContable.new(
          usuario_creador_id: usuario_creador_id,
          periodo_fiscal_id: periodo.id,
          fecha_equivalente: fecha,
          comentario: comentario,
          tipo: AsientoContable.automatico
        )
        asiento.get_sequence

        detalles = Array(proposal_value(propuesta, :lineas)).map do |linea|
          construir_detalle!(linea, asiento)
        end
        asiento.detalles_asientos_contables = detalles

        detalles.each do |detalle|
          detalle.valid?
          detalle.otras_validaciones({})
          raise ErrorPersistencia, detalle.errors.full_messages.join(' ') if detalle.errors.any?
        end

        resultado_balance = asiento.validate_detalles_amount(detalles)
        raise ErrorPersistencia, resultado_balance.get_msgs.join(' ') unless resultado_balance.status_valid
        raise ErrorPersistencia, asiento.errors.full_messages.join(' ') unless asiento.valid?

        asiento.save!
        detalles.each do |detalle|
          detalle.save! unless detalle.persisted?
          crear_evidencia_moneda!(detalle, propuesta) if detalle.evidencia_moneda_solicitada.present?
        end
        asiento
      rescue ActiveRecord::RecordInvalid => error
        raise ErrorPersistencia, error.record.errors.full_messages.join(' ')
      end

      def marcar_procesado!(evento, asiento)
        evento.cabeza_asiento_contable = asiento
        evento.estado = 'procesada'
        evento.procesado_at = Time.current
        evento.ultimo_error = nil
        evento.save!
      end

      def validar_balance_propuesta!(propuesta)
        lineas = Array(proposal_value(propuesta, :lineas))
        raise ErrorPersistencia, 'La propuesta no contiene líneas.' if lineas.empty?

        debitos = BigDecimal('0')
        creditos = BigDecimal('0')
        lineas.each do |linea|
          validar_atribucion_linea!(linea, propuesta)
          debito = line_value(linea, :valor_debito)
          credito = line_value(linea, :valor_credito)
          raise ErrorPersistencia, 'La línea debe definir débito o crédito, pero no ambos.' if debito.nil? == credito.nil?
          if debito
            debitos += normalizar_monto_propuesta(debito)
          else
            creditos += normalizar_monto_propuesta(credito)
          end
        end

        total_debito = normalizar_monto_propuesta(proposal_value(propuesta, :total_debito))
        total_credito = normalizar_monto_propuesta(proposal_value(propuesta, :total_credito))
        unless debitos == creditos && total_debito == debitos && total_credito == creditos
          raise ErrorPersistencia, 'La propuesta no está balanceada después de normalizar sus importes a seis decimales.'
        end
      end

      def validar_atribucion_linea!(linea, propuesta)
        tipos_ids = %i[tercero origen origen_detalle entidad]
        tipos_ids.each do |tipo|
          valor_tipo = line_value(linea, "#{tipo}_type".to_sym)
          valor_id = line_value(linea, "#{tipo}_id".to_sym)
          if valor_tipo.present? != valor_id.present?
            raise ErrorPersistencia, "La línea contiene una atribución incompleta para #{tipo}."
          end
        end

        if line_value(linea, :origen_type).to_s != proposal_value(propuesta, :origen_type).to_s ||
            line_value(linea, :origen_id).to_s != proposal_value(propuesta, :origen_id).to_s
          raise ErrorPersistencia, 'El origen de una línea no coincide con el documento de la contabilización.'
        end

        if line_value(linea, :cuenta_comun) == true && line_value(linea, :entidad_id).blank?
          raise ErrorPersistencia, 'Las líneas con cuenta común requieren identificar la entidad asociada.'
        end

        if line_value(linea, :evidencia_moneda).present?
          plantilla_linea_id = Integer(line_value(linea, :plantilla_linea_id), exception: false)
          unless plantilla_linea_id&.positive?
            raise ErrorPersistencia, 'La evidencia monetaria requiere la identidad estable de su línea de plantilla.'
          end
        end
      end

      def normalizar_monto_propuesta(value)
        monto = BigDecimal(value.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        unless monto.finite? && monto.positive? && monto <= DetalleAsientoContable::MAX_VALOR_DECIMAL
          raise ErrorPersistencia, 'La propuesta contiene un importe fuera del rango decimal(20,6) o que redondea a cero.'
        end
        monto
      rescue ArgumentError, TypeError, FloatDomainError
        raise ErrorPersistencia, 'La propuesta contiene un importe no numérico o no finito.'
      end

      def construir_detalle!(linea, asiento)
        auxiliar_id = line_value(linea, :cuenta_contable_auxiliar_id)
        auxiliar = CuentaContable.find_by(id: auxiliar_id, estado: true, is_control: false)
        raise ErrorPersistencia, 'La propuesta contiene una cuenta auxiliar inexistente o inactiva.' unless auxiliar
        control = CuentaContable.find_by(id: auxiliar.cuenta_control_id, estado: true, is_control: true)
        raise ErrorPersistencia, 'La cuenta auxiliar no tiene una cuenta control activa.' unless control

        control_id = line_value(linea, :cuenta_contable_control_id)
        if control_id.present? && control_id.to_s != control.id.to_s
          raise ErrorPersistencia, 'La cuenta control de la propuesta no corresponde a la cuenta auxiliar.'
        end

        debito = line_value(linea, :valor_debito)
        credito = line_value(linea, :valor_credito)
        raise ErrorPersistencia, 'La línea debe definir débito o crédito, pero no ambos.' if debito.nil? == credito.nil?

        detalle = DetalleAsientoContable.new(
          cabeza_asiento_contable: asiento,
          cuenta_contable_auxiliar_id: auxiliar.id,
          cuenta_contable_control_id: control.id,
          forma_pago: line_value(linea, :forma_pago),
          valor_debito: debito,
          valor_credito: credito,
          cuenta_comun: line_value(linea, :cuenta_comun) == true,
          tercero_type: line_value(linea, :tercero_type),
          rol_contable: line_value(linea, :rol_contable),
          tercero_id: line_value(linea, :tercero_id),
          origen_type: line_value(linea, :origen_type),
          origen_id: line_value(linea, :origen_id),
          origen_detalle_type: line_value(linea, :origen_detalle_type),
          origen_detalle_id: line_value(linea, :origen_detalle_id),
          entidad_type: line_value(linea, :entidad_type),
          entidad_id: line_value(linea, :entidad_id)
        )
        detalle.evidencia_moneda_solicitada = line_value(linea, :evidencia_moneda)
        detalle.linea_plantilla_id_solicitada = line_value(linea, :plantilla_linea_id)
        detalle
      end

      def crear_evidencia_moneda!(detalle, propuesta)
        snapshot = detalle.evidencia_moneda_solicitada
        raise ErrorPersistencia, 'La evidencia monetaria debe ser un objeto explícito.' unless snapshot.respond_to?(:key?)

        plantilla_linea_id = Integer(detalle.linea_plantilla_id_solicitada, exception: false)
        linea_plantilla = LineaPlantillaAsientoAutomatico.includes(:plantilla_asiento_automatico)
          .find_by(id: plantilla_linea_id)
        plantilla = linea_plantilla&.plantilla_asiento_automatico
        unless linea_plantilla && plantilla&.key.to_s == proposal_value(propuesta, :plantilla_key).to_s &&
            plantilla.version.to_s == proposal_value(propuesta, :plantilla_version).to_s
          raise ErrorPersistencia, 'La evidencia monetaria no coincide con la línea/versión de plantilla del posting.'
        end
        validar_procedencia_evidencia_moneda!(detalle, propuesta, linea_plantilla, snapshot)

        EvidenciaMonedaDetalleAsiento.create!(
          detalle_asiento_contable: detalle,
          linea_plantilla_asiento_automatico: linea_plantilla,
          divisa_id: line_value(snapshot, :divisa_id),
          es_moneda_funcional_snapshot: line_value(snapshot, :es_moneda_funcional_snapshot),
          tasa_cambio_id: line_value(snapshot, :tasa_cambio_id),
          divisa_codigo_snapshot: line_value(snapshot, :divisa_codigo_snapshot),
          importe_divisa: line_value(snapshot, :importe_divisa),
          tasa_aplicada: line_value(snapshot, :tasa_aplicada),
          fecha_tasa: line_value(snapshot, :fecha_tasa),
          fuente_tasa: line_value(snapshot, :fuente_tasa),
          ajuste_redondeo_funcional: line_value(snapshot, :ajuste_redondeo_funcional) || 0
        )
      rescue ArgumentError, TypeError
        raise ErrorPersistencia, 'La identidad de línea de plantilla para evidencia monetaria no es válida.'
      end

      def validar_procedencia_evidencia_moneda!(detalle, propuesta, linea_plantilla, snapshot)
        evento = proposal_value(propuesta, :evento_key).to_s
        fuente = line_value(snapshot, :fuente_tasa).to_s
        plantilla_key = proposal_value(propuesta, :plantilla_key).to_s
        rol = detalle.rol_contable.to_s
        selector_banco = linea_plantilla.selector_tipo == 'cuenta_bancaria' && linea_plantilla.selector_key.to_s == rol &&
          linea_plantilla.rol_contable_semantico(plantilla_key).to_s == rol &&
          ((rol == 'banco_origen' && plantilla_key == 'transferencia_salida') ||
            (rol == 'banco_destino' && plantilla_key == 'transferencia_entrada'))

        if fuente == 'snapshot_operativo'
          evento_esperado = { 'banco_origen' => 'transferencia_salida', 'banco_destino' => 'transferencia_entrada' }[rol]
          raise ErrorPersistencia, 'La evidencia operativa solo puede pertenecer a la línea bancaria exacta de una transferencia.' unless
            proposal_value(propuesta, :origen_type).to_s == 'Transferencia' && evento == evento_esperado && selector_banco

          transferencia = Transferencia.find_by(id: proposal_value(propuesta, :origen_id))
          raise ErrorPersistencia, 'La transferencia de origen no existe para validar su snapshot de moneda.' unless transferencia
          banco = rol == 'banco_origen' ? transferencia.cuenta_bancaria_origen : transferencia.cuenta_bancaria_destino
          codigo_divisa = banco&.divisa&.code.presence || banco&.divisa&.simbolo.presence || banco&.divisa&.nombre.presence
          es_moneda_funcional = transferencia.es_moneda_funcional_snapshot
          raise ErrorPersistencia, 'La transferencia no tiene snapshot histórico de moneda funcional.' unless [true, false].include?(es_moneda_funcional)
          monto = BigDecimal(transferencia.monto.to_s).round(6, BigDecimal::ROUND_HALF_UP)
          tasa = BigDecimal(transferencia.tasa.to_s).round(10, BigDecimal::ROUND_HALF_UP)
          coincide = banco && detalle.cuenta_contable_auxiliar_id.to_s == banco.cuenta_contable_id.to_s &&
            banco.divisa_id.to_s == transferencia.divisa_id.to_s &&
            line_value(snapshot, :divisa_id).to_s == transferencia.divisa_id.to_s &&
            [true, false].include?(line_value(snapshot, :es_moneda_funcional_snapshot)) &&
            line_value(snapshot, :es_moneda_funcional_snapshot) == es_moneda_funcional &&
            line_value(snapshot, :tasa_cambio_id).blank? && decimal_snapshot(line_value(snapshot, :importe_divisa), 6) == monto &&
            decimal_snapshot(line_value(snapshot, :tasa_aplicada), 10) == tasa &&
            line_value(snapshot, :divisa_codigo_snapshot).to_s == codigo_divisa.to_s &&
            line_value(snapshot, :fecha_tasa).to_s == transferencia.fecha_equivalente&.to_date&.iso8601
          raise ErrorPersistencia, 'La evidencia monetaria no coincide con los valores snapshot de la transferencia.' unless coincide
          return
        end

        if fuente == 'deposito_fx'
          validar_evidencia_liquidacion_deposito_fx!(detalle, propuesta, linea_plantilla, snapshot, rol)
          return
        end

        if fuente == 'reversa' && proposal_value(propuesta, :origen_type).to_s == 'LiquidacionTransferencia'
          reversas = {
            'transferencia_salida_reversion' => ['salida', 'banco_origen'],
            'transferencia_entrada_reversion' => ['entrada', 'banco_destino']
          }
          pierna_esperada, rol_esperado = reversas[evento]
          raise ErrorPersistencia, 'La evidencia de reversa solo puede conservar el snapshot de una línea bancaria original.' unless
            proposal_value(propuesta, :origen_type).to_s == 'LiquidacionTransferencia' && pierna_esperada &&
            rol == rol_esperado && selector_banco

          liquidacion = LiquidacionTransferencia.includes(cabeza_asiento_contable: { detalles_asientos_contables: :evidencia_moneda_detalle_asiento })
            .find_by(id: proposal_value(propuesta, :origen_id))
          originales = liquidacion&.cabeza_asiento_contable&.detalles_asientos_contables&.select do |linea|
            linea.rol_contable.to_s == rol_esperado && linea.cuenta_contable_auxiliar_id.to_s == liquidacion.cuenta_contable_banco_id.to_s
          end || []
          original = originales.one? ? originales.first : nil
          evidencia_original = original&.evidencia_moneda_detalle_asiento
          coincide = liquidacion&.pierna == pierna_esperada && evidencia_original &&
            evidencia_original.linea_plantilla_asiento_automatico_id.to_s == linea_plantilla.id.to_s &&
            valores_snapshot_iguales?(snapshot, evidencia_original)
          raise ErrorPersistencia, 'La reversa no conserva exactamente la evidencia monetaria de la línea bancaria original.' unless coincide
          return
        end

        if fuente == 'reversa' && proposal_value(propuesta, :origen_type).to_s == 'LiquidacionDeposito'
          liquidacion = LiquidacionDeposito.includes(cabeza_asiento_contable: { detalles_asientos_contables: :evidencia_moneda_detalle_asiento })
            .find_by(id: proposal_value(propuesta, :origen_id))
          original = liquidacion&.cabeza_asiento_contable&.detalles_asientos_contables&.find do |item|
            item.rol_contable.to_s == rol && item.evidencia_moneda_detalle_asiento.present?
          end
          original_evidencia = original&.evidencia_moneda_detalle_asiento
          coincide = original_evidencia && linea_plantilla.rol_contable_semantico(proposal_value(propuesta, :plantilla_key)).to_s == rol &&
            valores_snapshot_iguales?(snapshot, original_evidencia)
          raise ErrorPersistencia, 'La reversa del depósito debe copiar exactamente el snapshot monetario de cada rol original.' unless coincide
          return
        end

        if fuente == 'reversa' && proposal_value(propuesta, :origen_type).to_s == 'Nota'
          validar_evidencia_reversa_nota_venta_fx!(detalle, propuesta, linea_plantilla, snapshot, rol)
          return
        end

        if fuente == 'tasa_documento'
          raise ErrorPersistencia, 'La evidencia de factura solo está habilitada para ventas a crédito en moneda extranjera.' unless
            proposal_value(propuesta, :origen_type).to_s == 'CabeceraFactura' && evento == 'factura_venta_credito' &&
            %w[cuenta_por_cobrar ingreso_ventas descuento_ventas itbis_ventas].include?(rol)

          factura = CabeceraFactura.find_by(id: proposal_value(propuesta, :origen_id))
          unless factura&.tipo.to_s.casecmp('venta').zero? && factura.condicion.to_s.casecmp('Crédito').zero? &&
              Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new.venta_fx_snapshot_completo?(factura)
            raise ErrorPersistencia, 'La evidencia de factura requiere una venta a crédito con snapshot FX histórico completo.'
          end
          unless linea_plantilla.rol_contable_semantico(plantilla_key).to_s == rol
            raise ErrorPersistencia, 'La evidencia debe estar enlazada a la línea exacta del rol contable de la factura.'
          end

          origen_detalle = if detalle.origen_detalle_type == 'DetalleFactura'
            DetalleFactura.find_by(id: detalle.origen_detalle_id, cabecera_factura_id: factura.id)
          elsif detalle.origen_detalle_type.blank? && detalle.origen_detalle_id.blank?
            nil
          else
            raise ErrorPersistencia, 'La línea GL referencia un detalle que no pertenece a la factura.'
          end
          if linea_plantilla.ambito == 'detalle' && !origen_detalle
            raise ErrorPersistencia, 'La evidencia de una línea por detalle requiere el detalle exacto de la factura.'
          elsif linea_plantilla.ambito == 'documento' && origen_detalle
            raise ErrorPersistencia, 'La evidencia de una línea de documento no puede enlazarse a un detalle.'
          end

          expected = Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new.evidencia_para_linea(
            linea: linea_plantilla, factura: factura, detalle: origen_detalle
          )
          coincide = expected &&
            line_value(snapshot, :divisa_id).to_s == expected[:divisa_id].to_s &&
            line_value(snapshot, :es_moneda_funcional_snapshot) == false &&
            line_value(snapshot, :tasa_cambio_id).to_s == expected[:tasa_cambio_id].to_s &&
            line_value(snapshot, :divisa_codigo_snapshot).to_s == expected[:divisa_codigo_snapshot].to_s &&
            decimal_snapshot(line_value(snapshot, :importe_divisa), 6) == decimal_snapshot(expected[:importe_divisa], 6) &&
            decimal_snapshot(line_value(snapshot, :tasa_aplicada), 10) == decimal_snapshot(expected[:tasa_aplicada], 10) &&
            line_value(snapshot, :fecha_tasa).to_s == expected[:fecha_tasa].to_date.iso8601 &&
            decimal_snapshot(line_value(snapshot, :ajuste_redondeo_funcional) || 0, 6) == expected[:ajuste_redondeo_funcional].to_d
          raise ErrorPersistencia, 'La evidencia monetaria no coincide con el snapshot decimal de factura y detalle.' unless coincide
          return
        end

        if fuente == 'recibo_fx'
          validar_evidencia_tender_fx_recibo!(detalle, propuesta, linea_plantilla, snapshot, rol)
          return
        end

        if fuente == 'valor_en_libros'
          if %w[nota_credito_venta nota_debito_venta].include?(evento) && proposal_value(propuesta, :origen_type).to_s == 'Nota'
            validar_evidencia_nota_venta_fx!(detalle, propuesta, linea_plantilla, snapshot, rol)
            return
          end
          validar_evidencia_cxc_fx_recibo!(detalle, propuesta, linea_plantilla, snapshot, rol)
          return
        end

        if fuente == 'pago_suplidor_fx'
          validar_evidencia_pago_suplidor_fx!(detalle, propuesta, linea_plantilla, snapshot, rol)
          return
        end

        raise ErrorPersistencia, 'La fuente de evidencia monetaria aún no está habilitada para este escritor.'
      rescue ArgumentError, TypeError
        raise ErrorPersistencia, 'El snapshot monetario del posting contiene un importe, tasa o fecha inválidos.'
      end

      def validar_evidencia_nota_venta_fx!(detalle, propuesta, linea, snapshot, rol)
        nota = Nota.find_by(id: proposal_value(propuesta, :origen_id))
        permitido = nota && linea.ambito == 'detalle' && linea.selector_tipo == 'cuenta_origen' &&
          linea.selector_key == rol && linea.importe_key == 'valor_funcional' &&
          (proposal_value(propuesta, :evento_key).to_s == 'nota_debito_venta' ?
            AsientosAutomaticos::NotaDebitoVenta::LADOS[rol] : AsientosAutomaticos::NotaCreditoVenta::LADOS_NOTA[rol]) == linea.lado
        raise ErrorPersistencia, 'La evidencia FX requiere una línea histórica válida de la nota de venta.' unless permitido

        plan = if proposal_value(propuesta, :evento_key).to_s == 'nota_debito_venta'
          NotaDebitoVentaFx.new.preparar!(nota)
        else
          NotaCreditoVentaFx.new.preparar!(nota)
        end
        factura, origen, asiento, tasa = plan.values_at(:factura, :detalle, :asiento, :tasa)
        importe = plan[:importes][rol]
        originales = asiento.detalles_asientos_contables.where(rol_contable: rol)
        if %w[ingreso_ventas descuento_ventas].include?(rol)
          originales = originales.where(origen_detalle_type: 'DetalleFactura', origen_detalle_id: origen.detalle_factura_id)
        end
        historico = originales.one? ? originales.first : nil
        monto = plan.fetch(:montos_funcionales).fetch(rol)
        coincide = importe&.positive? && historico && detalle.origen_type == 'Nota' && detalle.origen_id == nota.id &&
          detalle.origen_detalle_type == 'DetalleFacturaNota' && detalle.origen_detalle_id == origen.id &&
          detalle.cuenta_contable_auxiliar_id == historico.cuenta_contable_auxiliar_id &&
          detalle.cuenta_contable_control_id == historico.cuenta_contable_control_id &&
          detalle.valor_debito.to_d == (linea.lado == 'debito' ? monto : 0) &&
          detalle.valor_credito.to_d == (linea.lado == 'credito' ? monto : 0) &&
          line_value(snapshot, :divisa_id).to_s == factura.divisa_id.to_s &&
          line_value(snapshot, :es_moneda_funcional_snapshot) == false &&
          line_value(snapshot, :tasa_cambio_id).to_s == factura.tasa_cambio_id.to_s &&
          line_value(snapshot, :divisa_codigo_snapshot).to_s == factura.divisa_codigo_snapshot.to_s &&
          decimal_snapshot(line_value(snapshot, :importe_divisa), 6) == importe &&
          decimal_snapshot(line_value(snapshot, :tasa_aplicada), 10) == tasa &&
          line_value(snapshot, :fecha_tasa).to_s == plan[:inicial].fecha_tasa.iso8601 &&
          decimal_snapshot(line_value(snapshot, :ajuste_redondeo_funcional) || 0, 6).zero?
        raise ErrorPersistencia, 'La evidencia FX no coincide con la factura y nota históricas.' unless coincide
      rescue NotaCreditoVentaFx::Error => error
        raise ErrorPersistencia, error.message
      end

      def validar_evidencia_reversa_nota_venta_fx!(detalle, propuesta, linea, snapshot, rol)
        nota_id = proposal_value(propuesta, :origen_id)
        raise ErrorPersistencia, 'La evidencia de reversa solo corresponde a una nota de venta.' unless
          %w[nota_credito_venta_reversion nota_debito_venta_reversion].include?(proposal_value(propuesta, :evento_key).to_s)

        evento_original = proposal_value(propuesta, :evento_key).to_s == 'nota_debito_venta_reversion' ? 'nota_debito_venta' : 'nota_credito_venta'
        evento = ContabilizacionAutomatica.find_by(evento_key: evento_original, origen_type: 'Nota', origen_id: nota_id,
          revision: 1, estado: 'procesada')
        asiento = evento&.cabeza_asiento_contable
        originales = asiento&.detalles_asientos_contables&.includes(:evidencia_moneda_detalle_asiento)&.where(
          rol_contable: rol, cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: detalle.cuenta_contable_control_id,
          origen_detalle_type: detalle.origen_detalle_type, origen_detalle_id: detalle.origen_detalle_id
        )&.to_a || []
        original = originales.one? ? originales.first : nil
        evidencia = original&.evidencia_moneda_detalle_asiento
        coincide = evento&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? && evidencia &&
          evidencia.linea_plantilla_asiento_automatico_id == linea.id && valores_snapshot_iguales?(snapshot, evidencia) &&
          decimal_snapshot(line_value(snapshot, :ajuste_redondeo_funcional) || 0, 6) == evidencia.ajuste_redondeo_funcional.to_d &&
          detalle.valor_debito.to_d == original.valor_credito.to_d && detalle.valor_credito.to_d == original.valor_debito.to_d &&
          detalle.tercero_type == original.tercero_type && detalle.tercero_id == original.tercero_id &&
          detalle.entidad_type == original.entidad_type && detalle.entidad_id == original.entidad_id
        raise ErrorPersistencia, 'La reversa FX debe copiar exactamente la línea y evidencia históricas de la nota.' unless coincide
      end

      def validar_evidencia_pago_suplidor_fx!(detalle, propuesta, linea, snapshot, rol)
        pago = PagoFactura.includes(:suplidor, :metodos_de_pago).find_by(id: proposal_value(propuesta, :origen_id))
        raise ErrorPersistencia, 'La evidencia FX requiere un pago a suplidor persistido.' unless
          proposal_value(propuesta, :evento_key).to_s == 'pago_suplidor_fx' &&
          proposal_value(propuesta, :origen_type).to_s == 'PagoFactura' && pago&.persisted?

        divisa_id = line_value(snapshot, :divisa_id)
        divisa = Divisa.find_by(id: divisa_id)
        codigo = divisa&.code.presence || divisa&.simbolo.presence || divisa&.nombre
        tasa = decimal_snapshot(line_value(snapshot, :tasa_aplicada), 10)
        importe = decimal_snapshot(line_value(snapshot, :importe_divisa), 6)
        fecha = line_value(snapshot, :fecha_tasa).to_s
        raise ErrorPersistencia, 'La evidencia FX requiere divisa activa, código, fecha y tasa válidos.' unless
          divisa&.estado? && !divisa.is_principal && line_value(snapshot, :es_moneda_funcional_snapshot) == false &&
          line_value(snapshot, :divisa_codigo_snapshot).to_s == codigo.to_s && fecha.present? && tasa.positive? && importe.positive?

        if rol == 'banco_pago_suplidor_fx'
          metodo = pago.metodos_de_pago.one? ? pago.metodos_de_pago.first : nil
          monto_gl = detalle.valor_credito.to_d.round(6, BigDecimal::ROUND_HALF_UP)
          coincide = linea.ambito == 'pago' && linea.selector_tipo == 'cuenta_bancaria' &&
            linea.selector_key == rol && metodo&.forma_pago == 'Transferencia' &&
            metodo.monto.to_d.round(6, BigDecimal::ROUND_HALF_UP) == pago.total.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
            importe == metodo.monto.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
            (importe * tasa).round(6, BigDecimal::ROUND_HALF_UP) == monto_gl &&
            detalle.valor_debito.to_d.zero? && fecha == pago.fecha_equivalente.to_date.iso8601
          raise ErrorPersistencia, 'La evidencia de banco FX no coincide con la transferencia y el crédito GL del pago.' unless coincide
        elsif rol == 'cuenta_por_pagar_fx'
          origen_detalle = if detalle.origen_detalle_type == 'PagoFacturaDetalle'
            PagoFacturaDetalle.includes(:cabecera_factura).find_by(id: detalle.origen_detalle_id, pago_factura_id: pago.id)
          end
          partida = origen_detalle && PartidaCuentaPagarDivisa.find_by(
            cabecera_factura_id: origen_detalle.cabecera_factura_id, evento: %w[factura apertura], lado: 'credito'
          )
          movimientos = partida && PartidaCuentaPagarDivisa.where(cabecera_factura_id: partida.cabecera_factura_id)
            .where('fecha_operacion <= ?', proposal_value(propuesta, :fecha).to_date).to_a
          saldos = movimientos&.each_with_object([0.to_d, 0.to_d]) do |mov, saldo|
            signo = mov.lado == 'credito' ? 1 : -1
            saldo[0] += signo * mov.importe_divisa
            saldo[1] += signo * mov.importe_funcional
          end
          carrying = saldos && saldos[0].positive? && (saldos[1] / saldos[0]).round(10, BigDecimal::ROUND_HALF_UP)
          importe_gl = detalle.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP)
          coincide = linea.ambito == 'aplicacion' && linea.selector_tipo == 'cuenta_origen' &&
            linea.selector_key == rol && origen_detalle&.persisted? && partida&.persisted? &&
            importe == origen_detalle.deposito.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
            tasa == carrying && importe_gl.positive? && detalle.valor_credito.to_d.zero? &&
            fecha == partida.fecha_tasa.to_date.iso8601 &&
            line_value(snapshot, :tasa_cambio_id).to_s == partida.tasa_cambio_id.to_s
          raise ErrorPersistencia, 'La evidencia de CxP FX no coincide con la aplicación ni el carrying histórico de la factura.' unless coincide
        else
          raise ErrorPersistencia, 'La plantilla de pago FX contiene un rol monetario no permitido.'
        end

        tasa_id = line_value(snapshot, :tasa_cambio_id)
        tasa_coincide = tasa_id.blank? || TasaCambio.where(
          id: tasa_id, divisa_id: divisa.id, fecha_equivalente: fecha
        ).exists?
        unless linea.rol_contable_semantico(proposal_value(propuesta, :plantilla_key)).to_s == rol && tasa_coincide
          raise ErrorPersistencia, 'La evidencia monetaria debe coincidir con el rol estable y su tasa de cambio.'
        end
      rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
        raise ErrorPersistencia, 'La evidencia del pago FX contiene una tasa, importe o fecha inválidos.'
      end

      def validar_evidencia_liquidacion_deposito_fx!(detalle, propuesta, linea, snapshot, rol)
        deposito = Deposito.includes(:cuenta_bancaria, :atestacion_monetaria).find_by(id: proposal_value(propuesta, :origen_id))
        tipo = { 'deposito_traslado_caja' => 'traslado_caja', 'deposito_cobro_vinculado' => 'cobro_vinculado',
          'deposito_otro' => 'otro', 'deposito_fx_traslado_caja' => 'traslado_caja',
          'deposito_fx_cobro_vinculado' => 'cobro_vinculado', 'deposito_fx_otro' => 'otro' }[proposal_value(propuesta, :evento_key).to_s]
        fecha_liquidacion = proposal_value(propuesta, :fecha).to_date
        origen_config = OrigenConfiguracionLiquidacionDeposito.joins(:configuracion_liquidacion_deposito)
          .where(tipo_origen: tipo).where('configuraciones_liquidaciones_depositos.publicada_at IS NOT NULL AND configuraciones_liquidaciones_depositos.vigente_desde <= ?', fecha_liquidacion)
          .order('configuraciones_liquidaciones_depositos.vigente_desde DESC, configuraciones_liquidaciones_depositos.version DESC').first
        tender = if tipo == 'cobro_vinculado'
          TenderReciboDivisa.includes(:cuenta_bancaria, :cuenta_contable, :recibos_ingreso).find_by(
            id: line_value(snapshot, :tender_recibo_divisa_id), recibos_ingreso_id: line_value(snapshot, :recibo_ingreso_id)
          )
        end
        atestacion = deposito&.atestacion_monetaria
        clasificacion = deposito&.es_moneda_funcional_snapshot
        divisa_id = deposito&.divisa_id
        importe_origen = deposito&.monto
        tasa_origen_guardada = deposito&.tasa
        valor_origen_guardado = deposito&.monto_local
        codigo = deposito&.divisa_codigo_snapshot
        if atestacion
          clasificacion = atestacion.es_moneda_funcional_snapshot
          divisa_id = atestacion.divisa_id
          importe_origen = atestacion.importe_divisa
          tasa_origen_guardada = atestacion.tasa_aplicada
          valor_origen_guardado = atestacion.importe_funcional
          codigo = atestacion.divisa_codigo_snapshot
        end
        if tender
          clasificacion = false
          divisa_id = tender.divisa_id
          importe_origen = tender.importe_divisa
          tasa_origen_guardada = tender.tasa_aplicada
          valor_origen_guardado = tender.importe_funcional
          codigo = tender.divisa_codigo_snapshot
        end
        tender_posting_valid = if tender
          recibo = tender.recibos_ingreso
          evento_recibo = ContabilizacionAutomatica.find_by(
            evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: recibo&.id, estado: 'procesada'
          )
          lineas_recibo = evento_recibo&.cabeza_asiento_contable&.detalles_asientos_contables&.includes(:evidencia_moneda_detalle_asiento)&.where(
            rol_contable: 'banco_recibo_fx', cuenta_contable_auxiliar_id: tender.cuenta_contable_id,
            origen_detalle_type: 'TenderReciboDivisa', origen_detalle_id: tender.id
          )&.to_a || []
          recibo&.estado == true && recibo.reversion_contable.nil? && evento_recibo&.procesada_historicamente? &&
            evento_recibo.cabeza_asiento_contable&.estado? && evento_recibo.cabeza_asiento_contable.is_validated? &&
            lineas_recibo.one? && lineas_recibo.first.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP) == tender.importe_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
            lineas_recibo.first.valor_credito.to_d.zero? &&
            lineas_recibo.first.evidencia_moneda_detalle_asiento&.then { |e| e.fuente_tasa == 'recibo_fx' &&
              e.divisa_id.to_s == tender.divisa_id.to_s && e.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) == tender.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
              e.tasa_aplicada.to_d.round(10, BigDecimal::ROUND_HALF_UP) == tender.tasa_aplicada.to_d.round(10, BigDecimal::ROUND_HALF_UP) &&
              e.fecha_tasa.to_date == tender.fecha_tasa.to_date }
        end
        fecha = line_value(snapshot, :fecha_tasa).to_s
        tasa = decimal_snapshot(line_value(snapshot, :tasa_aplicada), 10)
        importe = decimal_snapshot(line_value(snapshot, :importe_divisa), 6)
        unless deposito&.persisted? && clasificacion == false && codigo.present? && origen_config&.persisted? &&
            (tipo != 'cobro_vinculado' || (tender&.persisted? && tender_posting_valid && tender.cuenta_bancaria_id.to_s != deposito.cuenta_bancaria_id.to_s &&
              tender.cuenta_contable_id.to_s != deposito.cuenta_bancaria&.cuenta_contable_id.to_s &&
              tender.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) == deposito.monto.to_d.round(6, BigDecimal::ROUND_HALF_UP))) &&
            line_value(snapshot, :es_moneda_funcional_snapshot) == false && line_value(snapshot, :divisa_id).to_s == divisa_id.to_s &&
            line_value(snapshot, :divisa_codigo_snapshot).to_s == codigo.to_s && importe == importe_origen.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
            tasa.positive? && fecha.present? && decimal_snapshot(line_value(snapshot, :ajuste_redondeo_funcional) || 0, 6).zero? &&
            linea.rol_contable_semantico(proposal_value(propuesta, :plantilla_key)).to_s == rol
          raise ErrorPersistencia, 'La evidencia monetaria requiere un depósito FX y una línea de rol válida.'
        end
        origen = origen_config
        source = origen.fuente_tasa_fx
        expected_tasa, expected_id, expected_fecha = case source
        when 'snapshot_deposito' then [tasa_origen_guardada.to_d.round(10, BigDecimal::ROUND_HALF_UP), nil,
          (tender ? tender.fecha_tasa.to_date : deposito.fecha_equivalente.to_date).iso8601]
        when 'tasa_cambio_por_fecha'
          tasas = TasaCambio.where(divisa_id: divisa_id, fecha_equivalente: fecha_liquidacion).limit(2).to_a
          raise ErrorPersistencia, 'La evidencia FX del depósito no tiene una tasa única para la fecha publicada.' unless tasas.one?
          [tasas.first.valor.to_d.round(10, BigDecimal::ROUND_HALF_UP), tasas.first.id, fecha_liquidacion.iso8601]
        when 'captura_manual' then [tasa, nil, fecha_liquidacion.iso8601]
        else raise ErrorPersistencia, 'La fuente de tasa FX del depósito no está permitida.'
        end
        if rol == 'banco_deposito'
          coincide = linea.selector_tipo == 'cuenta_bancaria' && linea.selector_key == rol && tasa == expected_tasa &&
            line_value(snapshot, :tasa_cambio_id).to_s == expected_id.to_s && fecha == expected_fecha &&
            detalle.cuenta_contable_auxiliar_id.to_s == deposito.cuenta_bancaria.cuenta_contable_id.to_s &&
            (importe * tasa).round(6, BigDecimal::ROUND_HALF_UP) == (detalle.valor_debito.to_d.presence || detalle.valor_credito.to_d).round(6, BigDecimal::ROUND_HALF_UP)
        elsif rol == 'cuenta_contrapartida_deposito'
          tasa_origen = tasa_origen_guardada.to_d.round(10, BigDecimal::ROUND_HALF_UP)
          tasa_esperada = origen.tratamiento_valor_origen_fx == 'conservar_valor_libros' ? tasa_origen : expected_tasa
          fecha_base = tender ? tender.fecha_tasa.to_date : deposito.fecha_equivalente.to_date
          fecha_esperada = origen.tratamiento_valor_origen_fx == 'conservar_valor_libros' ? fecha_base.iso8601 : fecha_liquidacion.iso8601
          monto_esperado = origen.tratamiento_valor_origen_fx == 'conservar_valor_libros' ? valor_origen_guardado.to_d.round(6, BigDecimal::ROUND_HALF_UP) : (importe * tasa).round(6, BigDecimal::ROUND_HALF_UP)
          coincide = linea.selector_tipo == 'cuenta_origen' && linea.selector_key == rol && tasa == tasa_esperada && fecha == fecha_esperada &&
            detalle.cuenta_contable_auxiliar_id.to_s == (tender ? tender.cuenta_contable_id :
              (origen.modo_contrapartida == 'cuenta_fija' ? origen.cuenta_contable_id : deposito.cuenta_contable_contrapartida_id)).to_s &&
            monto_esperado == (detalle.valor_credito.to_d.presence || detalle.valor_debito.to_d).round(6, BigDecimal::ROUND_HALF_UP)
        else
          raise ErrorPersistencia, 'La plantilla de depósito FX contiene un rol con evidencia monetaria no permitido.'
        end
        raise ErrorPersistencia, 'La evidencia monetaria del depósito FX no coincide con su origen, tasa o importe GL.' unless coincide
      rescue ArgumentError, TypeError, NoMethodError
        raise ErrorPersistencia, 'La evidencia FX del depósito contiene datos inválidos.'
      end

      def validar_evidencia_tender_fx_recibo!(detalle, propuesta, linea, snapshot, rol)
        recibo = RecibosIngreso.find_by(id: proposal_value(propuesta, :origen_id))
        tenders = recibo&.tenders_recibo_divisas&.includes(:cuenta_bancaria)
        tender = if detalle.origen_detalle_type == 'TenderReciboDivisa'
          tenders&.find_by(id: detalle.origen_detalle_id)
        elsif detalle.origen_detalle_type.blank? && detalle.origen_detalle_id.blank? && tenders&.count == 1
          tenders.first
        end
        esperado = rol == 'banco_recibo_fx' && proposal_value(propuesta, :origen_type).to_s == 'RecibosIngreso' &&
          proposal_value(propuesta, :evento_key).to_s == 'recibo_ingreso' && linea.ambito == 'pago' &&
          linea.selector_tipo == 'cuenta_bancaria' && linea.selector_key == 'banco_recibo_fx' &&
          linea.rol_contable_semantico.to_s == 'banco_recibo_fx'
        raise ErrorPersistencia, 'La evidencia de tasa recibida solo corresponde al rol de banco FX del recibo.' unless esperado && recibo && tender

        cuenta_bancaria = tender.cuenta_bancaria
        divisa = tender.divisa
        tasa = BigDecimal(tender.tasa_aplicada.to_s).round(10, BigDecimal::ROUND_HALF_UP)
        monto = BigDecimal(tender.importe_divisa.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        moneda_funcional = tender.divisa_funcional
        coincide = tender.recibos_ingreso_id.to_s == recibo.id.to_s && cuenta_bancaria&.estado? &&
          detalle.cuenta_contable_auxiliar_id.to_s == tender.cuenta_contable_id.to_s &&
          divisa&.estado? && divisa.is_principal == false &&
          line_value(snapshot, :divisa_id).to_s == tender.divisa_id.to_s &&
          line_value(snapshot, :es_moneda_funcional_snapshot) == false && line_value(snapshot, :tasa_cambio_id).to_s == tender.tasa_cambio_id.to_s &&
          line_value(snapshot, :divisa_codigo_snapshot).to_s == tender.divisa_codigo_snapshot.to_s &&
          decimal_snapshot(line_value(snapshot, :importe_divisa), 6) == monto &&
          decimal_snapshot(line_value(snapshot, :tasa_aplicada), 10) == tasa &&
          line_value(snapshot, :fecha_tasa).to_s == tender.fecha_tasa&.iso8601 &&
          moneda_funcional&.estado? && moneda_funcional.is_principal &&
          moneda_funcional.id.to_s == tender.divisa_funcional_id.to_s &&
          decimal_snapshot(line_value(snapshot, :ajuste_redondeo_funcional) || 0, 6).zero?
        raise ErrorPersistencia, 'La evidencia del tender FX no coincide con el snapshot persisted de tasa y banco.' unless coincide
      end

      def validar_evidencia_cxc_fx_recibo!(detalle, propuesta, linea, snapshot, rol)
        recibo = RecibosIngreso.find_by(id: proposal_value(propuesta, :origen_id))
        origen = if detalle.origen_detalle_type == 'DetalleRecibo'
          DetalleRecibo.find_by(id: detalle.origen_detalle_id, recibos_ingreso_id: recibo&.id)
        end
        factura = origen&.cabecera_factura
        permitido = rol == 'cuenta_por_cobrar' && propuesta_valor_fx?(propuesta) &&
          linea.ambito == 'aplicacion' && linea.selector_tipo == 'cuenta_origen' &&
          linea.selector_key == 'cuenta_por_cobrar_fx' && linea.importe_key == 'valor_funcional_cxc_liberado' &&
          linea.rol_contable_semantico.to_s == 'cuenta_por_cobrar_fx'
        raise ErrorPersistencia, 'La evidencia de CxC en libros solo corresponde al rol histórico de aplicación FX.' unless permitido && origen && factura

        eventos = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura.id)
          .where('fecha_operacion <= ?', proposal_value(propuesta, :fecha).to_date)
          .where.not(evento: 'cobro', origen_type: 'RecibosIngreso', origen_id: recibo.id)
          .order(:fecha_operacion, :id).to_a
        saldo_divisa = BigDecimal('0')
        saldo_funcional = BigDecimal('0')
        eventos.each do |partida|
          signo = partida.lado == 'debito' ? BigDecimal('1') : BigDecimal('-1')
          saldo_divisa += signo * BigDecimal(partida.importe_divisa.to_s)
          saldo_funcional += signo * BigDecimal(partida.importe_funcional.to_s)
        end
        importe_aplicado = BigDecimal(origen.deposito.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        raise ErrorPersistencia, 'El subledger no contiene un saldo FX positivo antes de aplicar el recibo.' unless saldo_divisa.positive? && saldo_funcional.positive? && importe_aplicado.positive? && importe_aplicado <= saldo_divisa
        liberado = if importe_aplicado.round(6, BigDecimal::ROUND_HALF_UP) == saldo_divisa.round(6, BigDecimal::ROUND_HALF_UP)
          saldo_funcional.round(6, BigDecimal::ROUND_HALF_UP)
        else
          (importe_aplicado / saldo_divisa * saldo_funcional).round(6, BigDecimal::ROUND_HALF_UP)
        end
        carrying = (liberado / importe_aplicado).round(10, BigDecimal::ROUND_HALF_UP)
        coincide = factura.divisa_id.to_s == line_value(snapshot, :divisa_id).to_s &&
          line_value(snapshot, :es_moneda_funcional_snapshot) == false &&
          line_value(snapshot, :tasa_cambio_id).blank? &&
          line_value(snapshot, :divisa_codigo_snapshot).to_s == factura.divisa_codigo_snapshot.to_s &&
          decimal_snapshot(line_value(snapshot, :importe_divisa), 6) == importe_aplicado &&
          decimal_snapshot(line_value(snapshot, :tasa_aplicada), 10) == carrying &&
          line_value(snapshot, :fecha_tasa).to_s == proposal_value(propuesta, :fecha).to_date.iso8601 &&
          decimal_snapshot(line_value(snapshot, :ajuste_redondeo_funcional) || 0, 6).zero? &&
          (detalle.valor_credito.to_d.round(6, BigDecimal::ROUND_HALF_UP) == liberado)
        raise ErrorPersistencia, 'La evidencia de CxC no coincide con el saldo funcional histórico del subledger.' unless coincide
      end

      def propuesta_valor_fx?(propuesta)
        proposal_value(propuesta, :origen_type).to_s == 'RecibosIngreso' &&
          proposal_value(propuesta, :evento_key).to_s == 'recibo_ingreso'
      end

      def valores_snapshot_iguales?(snapshot, evidencia_original)
        line_value(snapshot, :divisa_id).to_s == evidencia_original.divisa_id.to_s &&
          line_value(snapshot, :es_moneda_funcional_snapshot) == evidencia_original.es_moneda_funcional_snapshot &&
          line_value(snapshot, :tasa_cambio_id).to_s == evidencia_original.tasa_cambio_id.to_s &&
          line_value(snapshot, :divisa_codigo_snapshot).to_s == evidencia_original.divisa_codigo_snapshot.to_s &&
          decimal_snapshot(line_value(snapshot, :importe_divisa), 6) == evidencia_original.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
          decimal_snapshot(line_value(snapshot, :tasa_aplicada), 10) == evidencia_original.tasa_aplicada.to_d.round(10, BigDecimal::ROUND_HALF_UP) &&
          line_value(snapshot, :fecha_tasa).to_s == evidencia_original.fecha_tasa.iso8601
      end

      def decimal_snapshot(value, escala)
        raise ArgumentError unless value.present?

        BigDecimal(value.to_s).round(escala, BigDecimal::ROUND_HALF_UP)
      end

      def registrar_fallo(propuesta, identidad, clave, fingerprint, error)
        ActiveRecord::Base.transaction(requires_new: true) do
          AdvisoryLock.acquire!("contabilizacion-automatica:#{clave}")
          evento = ContabilizacionAutomatica.lock.find_by(idempotency_key: clave)
          next if evento&.procesada_historicamente?
          next if evento && evento.fingerprint != fingerprint

          evento ||= crear_evento!(propuesta, identidad, clave, fingerprint)
          evento.estado = 'fallida'
          evento.intentos += 1
          evento.ultimo_intento_at = Time.current
          evento.ultimo_error = error.message.to_s[0, 4000]
          evento.save!
        end
      rescue StandardError => error_al_registrar
        Rails.logger.error("No se pudo guardar el fallo de contabilización #{clave}: #{error_al_registrar.class}")
      end

      def proposal_value(propuesta, key)
        value(propuesta, key)
      end

      def line_value(linea, key)
        value(linea, key)
      end

      def value(hash, key)
        return hash[key] if hash.respond_to?(:key?) && hash.key?(key)
        return hash[key.to_s] if hash.respond_to?(:key?) && hash.key?(key.to_s)

        nil
      end
    end
  end
end
