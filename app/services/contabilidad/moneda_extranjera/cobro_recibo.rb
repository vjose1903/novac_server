require 'bigdecimal'

module Contabilidad
  module MonedaExtranjera
    class CobroRecibo
      class Error < StandardError; end

      TENDER_PERMITIDOS = %w[Cheque Tarjeta Transferencia].freeze

      def procesar!(recibo:, pagos_fx:)
        FeatureGateMonedaExtranjera.asegurar_recibo_fx_habilitado!
        FeatureGateMonedaExtranjera.asegurar_partida_cxc_fx_habilitada!(evento: 'cobro')
        raise Error, 'El recibo FX debe estar persistido.' unless recibo.is_a?(RecibosIngreso) && recibo.persisted?

        ActiveRecord::Base.transaction(requires_new: true) do
          detalles = recibo.detalle_recibos.includes(:cabecera_factura).order(:id).lock.to_a
          pagos = recibo.metodos_de_pago.order(:id).lock.to_a
          validar_operacion!(recibo, detalles, pagos, pagos_fx)
          factura_id = detalles.first.cabecera_factura_id
          Contabilidad::AdvisoryLock.acquire!("cxc-fx-cobro:factura:#{factura_id}")
          factura = CabeceraFactura.lock.find(factura_id)
          moneda = moneda_funcional!(factura)
          configuracion, politica = politica_recibo!(recibo.fecha_equivalente.to_date)
          divisa = divisa_fx!(factura)
          saldo = saldo_en_libros!(factura, recibo.fecha_equivalente.to_date)
          importe_aplicado = decimal!(detalles.first.deposito, 'El importe aplicado')
          raise Error, 'El importe aplicado supera el saldo actual de la factura.' if importe_aplicado > saldo[:divisa]

          importe_liberado = if importe_aplicado.round(6, BigDecimal::ROUND_HALF_UP) == saldo[:divisa].round(6, BigDecimal::ROUND_HALF_UP)
            saldo[:funcional].round(6, BigDecimal::ROUND_HALF_UP)
          else
            (importe_aplicado / saldo[:divisa] * saldo[:funcional]).round(6, BigDecimal::ROUND_HALF_UP)
          end
          raise Error, 'El valor funcional liberado debe ser mayor que cero.' unless importe_liberado.positive?
          tasa_carrying = (importe_liberado / importe_aplicado).round(10, BigDecimal::ROUND_HALF_UP)
          metodo_pago = pagos.first
          input_pago = Array(pagos_fx).first
          tender = crear_tender_snapshot!(recibo, metodo_pago, input_pago, divisa, moneda, configuracion, politica)
          importe_recibido = BigDecimal(tender.importe_funcional.to_s).round(6, BigDecimal::ROUND_HALF_UP)
          diferencia = (importe_recibido - importe_liberado).round(6, BigDecimal::ROUND_HALF_UP)

          plantilla = plantilla_vigente!(recibo.fecha_equivalente.to_date)
          validar_roles_fx!(plantilla)
          por_detalle = {
            "DetalleRecibo:#{detalles.first.id}" => {
              deposito: BigDecimal('0'), mora: BigDecimal('0'),
              valor_funcional_cxc_liberado: importe_liberado
            }
          }
          contexto = {
            recibo: recibo, recibo_fx: true, tercero: recibo.cliente, entidad: recibo.cliente,
            detalles: detalles, pagos: pagos, tender_recibo_divisa: tender,
            cuenta_bancaria: tender.cuenta_bancaria,
            configuracion_moneda_extranjera: configuracion,
            politica_moneda_extranjera: politica,
            evidencia_moneda_por_rol: {
              'banco_recibo_fx' => evidencia_tender(tender),
              'cuenta_por_cobrar_fx' => evidencia_cxc(divisa, importe_aplicado, tasa_carrying, recibo.fecha_equivalente.to_date)
            }
          }
          propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
            plantilla: plantilla, fecha: recibo.fecha_equivalente.to_date, evento_key: 'recibo_ingreso',
            origen_type: 'RecibosIngreso', origen_id: recibo.id, revision: 1,
            importes: {
              total: recibo.total, valor_funcional_recibido: importe_recibido,
              diferencia_realizada: diferencia, deposito: 0, mora: 0
            }, contexto: contexto, importes_por_detalle: por_detalle,
            conversion_factor: BigDecimal('1')
          )
          asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
            propuesta: propuesta, usuario_creador_id: recibo.user_id,
            comentario: "Cobro FX del recibo de ingreso ##{recibo.id}"
          )
          detalle_gl = detalle_cxc_asiento!(asiento, factura, recibo.cliente)
          partida = PartidaCuentaCobrarDivisa.create!(
            cabecera_factura: factura, cliente: recibo.cliente, divisa: divisa,
            configuracion_moneda_extranjera: configuracion,
            configuracion_moneda_extranjera_version: configuracion.version,
            detalle_asiento_contable: detalle_gl, evento: 'cobro', lado: 'credito',
            fuente_tasa: 'valor_en_libros', divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
            idempotency_key: "recibo_fx:#{recibo.id}:cxc:#{detalles.first.id}",
            origen: recibo, origen_detalle: detalles.first,
            revision: siguiente_revision_cobro(factura),
            fecha_operacion: recibo.fecha_equivalente.to_date, fecha_tasa: recibo.fecha_equivalente.to_date,
            importe_divisa: importe_aplicado, tasa_aplicada: tasa_carrying, importe_funcional: importe_liberado
          )
          aplicacion = AplicacionReciboDivisa.create!(
            detalle_recibo: detalles.first, recibos_ingreso: recibo, cabecera_factura: factura,
            cliente: recibo.cliente, divisa: divisa, partida_cuenta_cobrar_divisa: partida,
            divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
            fecha_operacion: recibo.fecha_equivalente.to_date,
            importe_aplicado_divisa: importe_aplicado, tasa_carrying_aplicada: tasa_carrying,
            importe_funcional_liberado: importe_liberado,
            idempotency_key: "recibo_fx:#{recibo.id}:aplicacion:#{detalles.first.id}"
          )
          DistribucionTenderAplicacionDivisa.create!(
            recibos_ingreso: recibo, tender_recibo_divisa: tender, aplicacion_recibo_divisa: aplicacion,
            divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
            importe_tender_divisa: importe_aplicado, importe_aplicado_divisa: importe_aplicado,
            importe_funcional_recibido: importe_recibido, importe_funcional_liberado: importe_liberado,
            idempotency_key: "recibo_fx:#{recibo.id}:distribucion:#{detalles.first.id}"
          )
          ajustar_balance_cliente!(recibo.cliente_id, importe_liberado)
          asiento
        end
      rescue FeatureGateMonedaExtranjera::Error => error
        raise Error, error.message
      rescue ActiveRecord::RecordInvalid => error
        raise Error, error.record.errors.full_messages.join(' ')
      rescue ActiveRecord::RecordNotUnique
        raise Error, 'El cobro FX ya fue registrado por otra solicitud. Recargue el recibo para revisar su estado.'
      end

      private

      def validar_operacion!(recibo, detalles, pagos, pagos_fx)
        raise Error, 'El primer flujo de cobro FX admite una factura, una aplicación y un tender.' unless detalles.one? && pagos.one? && Array(pagos_fx).one?
        factura = detalles.first.cabecera_factura
        unless factura&.tipo.to_s.casecmp('venta').zero? && factura.condicion.to_s.casecmp('crédito').zero? &&
            factura.estado? && factura.cliente_id.to_s == recibo.cliente_id.to_s && factura.divisa&.estado? && !factura.divisa.is_principal
          raise Error, 'El cobro FX requiere una factura de venta a crédito, activa y en moneda extranjera del mismo cliente.'
        end
        detalle = detalles.first
        deposito = decimal!(detalle.deposito, 'El importe aplicado')
        mora = decimal_no_negativo!(detalle.mora || 0, 'La mora')
        raise Error, 'El primer flujo FX no admite mora.' unless mora.zero?
        raise Error, 'El primer flujo FX no admite sobrepago, devuelta ni anticipos.' unless
          deposito.positive? && deposito.round(6) == BigDecimal(recibo.total.to_s).round(6) &&
            BigDecimal(pagos.first.monto.to_s).round(6) == deposito.round(6) && BigDecimal((recibo.devuelta || 0).to_s).zero?
        raise Error, 'El tender FX debe ser un cheque, tarjeta o transferencia.' unless TENDER_PERMITIDOS.include?(pagos.first.forma_pago)
        raise Error, 'El recibo ya tiene snapshots FX.' if recibo.tenders_recibo_divisas.exists? || recibo.aplicaciones_recibo_divisas.exists?
      end

      def moneda_funcional!(factura)
        divisa = Divisa.find_by(id: factura.divisa_funcional_id, estado: true, is_principal: true)
        raise Error, 'La factura no conserva una moneda funcional activa válida.' unless divisa && factura.divisa_funcional_codigo_snapshot.present?
        codigo = codigo_divisa(divisa)
        raise Error, 'La moneda funcional actual ya no coincide con el snapshot de la factura.' unless
          codigo.to_s == factura.divisa_funcional_codigo_snapshot.to_s

        divisa
      end

      def politica_recibo!(fecha)
        configuracion = ::ConfiguracionMonedaExtranjera.includes(:politicas_monedas_extranjeras)
          .where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha)
          .order(vigente_desde: :desc, version: :desc).first
        politica = configuracion&.politicas_monedas_extranjeras&.find { |item| item.evento_key == 'recibo_ingreso' }
        raise Error, 'No existe una política publicada de recibos FX vigente para la fecha del cobro.' unless politica
        raise Error, 'La política FX no tiene cuentas nominales válidas para ganancia/pérdida.' unless
          politica.cuenta_ganancia_realizada&.estado? && politica.cuenta_perdida_realizada&.estado?

        [configuracion, politica]
      end

      def divisa_fx!(factura)
        divisa = Divisa.find_by(id: factura.divisa_id, estado: true)
        raise Error, 'La divisa extranjera de la factura está inactiva o no existe.' unless divisa && !divisa.is_principal
        divisa
      end

      def saldo_en_libros!(factura, fecha)
        partidas = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura.id)
          .where('fecha_operacion <= ?', fecha).order(:fecha_operacion, :id).lock.to_a
        raise Error, 'La factura tiene eventos posteriores al recibo; no se puede registrar un cobro retroactivo.' if
          PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura.id).where('fecha_operacion > ?', fecha).exists?
        inicial = partidas.select { |partida| %w[factura apertura].include?(partida.evento) }
        raise Error, 'El subledger no tiene una única partida inicial verificable para esta factura.' unless
          inicial.one? && inicial.first.origen_inicial_coincide?
        saldos = partidas.each_with_object({ divisa: BigDecimal('0'), funcional: BigDecimal('0') }) do |partida, saldo|
          signo = partida.lado == 'debito' ? BigDecimal('1') : BigDecimal('-1')
          saldo[:divisa] += signo * BigDecimal(partida.importe_divisa.to_s)
          saldo[:funcional] += signo * BigDecimal(partida.importe_funcional.to_s)
        end
        raise Error, 'El saldo CxC de la factura no es positivo o tiene una divergencia entre moneda original y funcional.' unless
          saldos[:divisa].positive? && saldos[:funcional].positive?
        saldos
      end

      def crear_tender_snapshot!(recibo, metodo, input, divisa, moneda, configuracion, politica)
        attrs = input.respond_to?(:to_h) ? input.to_h.symbolize_keys : {}
        raise Error, 'La divisa del tender debe coincidir con la factura FX.' unless attrs[:divisa_id].to_s == divisa.id.to_s
        banco = CuentaBancaria.lock.includes(:divisa, :cuenta_contable).find_by(id: attrs[:cuenta_bancaria_id])
        unless banco&.estado? && banco.divisa_id.to_s == divisa.id.to_s && banco.cuenta_contable&.estado? &&
            banco.cuenta_contable.is_control == false && banco.cuenta_contable.tipo == 'R' &&
            banco.cuenta_contable.origen == 'D' && banco.cuenta_contable.grupo_cuenta&.grupo.to_i == 1 &&
            banco.cuenta_contable.cuenta_control&.estado? && banco.cuenta_contable.cuenta_control.is_control
          raise Error, 'Seleccione una cuenta bancaria activa en la misma divisa del tender.'
        end
        tasa, tasa_id = tasa_tender!(attrs, metodo, divisa, recibo.fecha_equivalente.to_date, politica)
        importe = BigDecimal(metodo.monto.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        funcional = (importe * tasa).round(6, BigDecimal::ROUND_HALF_UP)
        codigo = codigo_divisa(divisa)
        funcional_codigo = codigo_divisa(moneda)
        TenderReciboDivisa.create!(
          metodo_de_pago: metodo, recibos_ingreso: recibo, divisa: divisa,
          tasa_cambio_id: tasa_id, configuracion_moneda_extranjera: configuracion,
          configuracion_moneda_extranjera_version: configuracion.version,
          divisa_funcional: moneda, divisa_codigo_snapshot: codigo,
          divisa_funcional_codigo_snapshot: funcional_codigo, fuente_tasa: politica.fuente_tasa,
          idempotency_key: "recibo_fx:#{recibo.id}:tender:#{metodo.id}",
          fecha_operacion: recibo.fecha_equivalente.to_date, fecha_tasa: recibo.fecha_equivalente.to_date,
          importe_divisa: importe, tasa_aplicada: tasa, importe_funcional: funcional,
          cuenta_bancaria: banco, cuenta_contable: banco.cuenta_contable,
          cuenta_contable_codigo_snapshot: banco.cuenta_contable.codigo
        )
      end

      def tasa_tender!(attrs, metodo, divisa, fecha, politica)
        raise Error, 'La moneda del método de pago debe coincidir con la factura.' if attrs[:divisa_id].to_s != divisa.id.to_s
        if politica.fuente_tasa == 'tasa_cambio_por_fecha'
          tasas = TasaCambio.where(divisa_id: divisa.id, fecha_equivalente: fecha).limit(2).to_a
          raise Error, 'Debe existir exactamente una tasa de cambio para la divisa y fecha efectiva del recibo.' unless tasas.one?
          tasa = tasas.first
          valor = decimal_tasa!(tasa.valor)
          [valor, tasa.id]
        else
          raise Error, 'La tasa manual no debe incluir una referencia a una tasa de cambio.' if attrs[:tasa_cambio_id].present?
          [decimal_tasa!(attrs[:tasa_aplicada]), nil]
        end
      end

      def siguiente_revision_cobro(factura)
        PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura.id, evento: 'cobro')
          .maximum(:revision).to_i + 1
      end

      def ajustar_balance_cliente!(cliente_id, importe_funcional)
        resultado = Cliente.calculate_balance_cliente(cliente_id, importe_funcional.to_f, '-', true)
        return if resultado.status_valid

        raise Error, resultado.get_msgs.to_a.join(' ').presence || 'No se pudo actualizar el saldo funcional del cliente.'
      end

      def plantilla_vigente!(fecha)
        plantillas = PlantillaAsientoAutomatico.vigente('recibo_ingreso', fecha).limit(2).to_a
        raise Error, 'No hay una única plantilla vigente para recibos de ingreso.' unless plantillas.one?
        plantillas.first.validar_completa!
        plantillas.first
      end

      def validar_roles_fx!(plantilla)
        roles = %w[cuenta_por_cobrar_fx banco_recibo_fx ganancia_realizada perdida_realizada]
        encontrados = plantilla.lineas_plantillas_asientos_automaticos.to_a.group_by(&:rol_contable_semantico)
        raise Error, 'La plantilla vigente no tiene las cuatro líneas requeridas para cobros FX.' unless roles.all? { |rol| encontrados[rol]&.one? }
      end

      def detalle_cxc_asiento!(asiento, factura, cliente)
        detalles = asiento.detalles_asientos_contables.where(rol_contable: 'cuenta_por_cobrar',
          tercero_type: 'Cliente', tercero_id: cliente.id, origen_type: 'RecibosIngreso').to_a
        raise Error, 'El asiento FX no generó una línea única para la CxC histórica.' unless detalles.one?
        detalles.first
      end

      def evidencia_tender(tender)
        {
          fuente_tasa: 'recibo_fx', divisa_id: tender.divisa_id, es_moneda_funcional_snapshot: false,
          tasa_cambio_id: tender.tasa_cambio_id, divisa_codigo_snapshot: tender.divisa_codigo_snapshot,
          importe_divisa: tender.importe_divisa, tasa_aplicada: tender.tasa_aplicada,
          fecha_tasa: tender.fecha_tasa, ajuste_redondeo_funcional: 0
        }
      end

      def evidencia_cxc(divisa, importe, tasa, fecha)
        {
          fuente_tasa: 'valor_en_libros', divisa_id: divisa.id, es_moneda_funcional_snapshot: false,
          tasa_cambio_id: nil, divisa_codigo_snapshot: codigo_divisa(divisa),
          importe_divisa: importe, tasa_aplicada: tasa, fecha_tasa: fecha,
          ajuste_redondeo_funcional: 0
        }
      end

      def decimal!(value, label)
        decimal = BigDecimal(value.to_s)
        raise Error, "#{label} debe ser finito y positivo." unless decimal.finite? && decimal.positive?
        decimal
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, "#{label} no es válido."
      end

      def decimal_no_negativo!(value, label)
        decimal = BigDecimal(value.to_s)
        raise Error, "#{label} debe ser finito y no negativo." unless decimal.finite? && !decimal.negative?
        decimal
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, "#{label} no es válido."
      end

      def decimal_tasa!(value)
        tasa = BigDecimal(value.to_s)
        unless tasa.finite? && tasa.positive? && tasa.round(10, BigDecimal::ROUND_HALF_UP) == tasa
          raise Error, 'La tasa del tender debe ser finita, positiva y tener hasta diez decimales.'
        end
        tasa
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, 'La tasa del tender no es válida.'
      end

      def codigo_divisa(divisa)
        divisa.code.presence || divisa.simbolo.presence || divisa.nombre
      end
    end
  end
end
