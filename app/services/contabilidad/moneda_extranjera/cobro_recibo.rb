require 'bigdecimal'

module Contabilidad
  module MonedaExtranjera
    class CobroRecibo
      class Error < StandardError; end

      TENDER_PERMITIDOS = %w[Cheque Tarjeta Transferencia].freeze

      def procesar!(recibo:, pagos_fx:, distribuciones_fx: nil)
        FeatureGateMonedaExtranjera.asegurar_recibo_fx_habilitado!
        FeatureGateMonedaExtranjera.asegurar_partida_cxc_fx_habilitada!(evento: 'cobro')
        raise Error, 'El recibo FX debe estar persistido.' unless recibo.is_a?(RecibosIngreso) && recibo.persisted?

        ActiveRecord::Base.transaction(requires_new: true) do
          detalles = recibo.detalle_recibos.includes(:cabecera_factura).order(:id).lock.to_a
          pagos = recibo.metodos_de_pago.order(:id).lock.to_a
          factura_ids = detalles.map(&:cabecera_factura_id).sort
          factura_ids.each { |id| Contabilidad::AdvisoryLock.acquire!("cxc-fx-cobro:factura:#{id}") }
          raise Error, 'Una factura tiene una nota electrónica FX pendiente de resolución fiscal.' if
            ReservaNotaCreditoVentaFx.para_facturas?(factura_ids)
          facturas = CabeceraFactura.where(id: factura_ids).order(:id).lock.index_by(&:id)
          plan = preparar!(recibo: recibo, detalles: detalles, pagos: pagos, pagos_fx: pagos_fx,
            distribuciones_fx: distribuciones_fx, facturas: facturas, persistir: true)
          factura, divisa, configuracion, aplicaciones, tenders, matriz = plan.values_at(
            :factura, :divisa, :configuracion, :aplicaciones, :tenders, :matriz)
          importe_liberado = aplicaciones.sum { |a| a[:liberado] }
          propuesta = propuesta!(recibo, detalles, pagos, plan)
          asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
            propuesta: propuesta, usuario_creador_id: recibo.user_id,
            comentario: "Cobro FX del recibo de ingreso ##{recibo.id}"
          )
          aplicaciones.each do |a|
            detalle_gl = detalle_cxc_asiento!(asiento, a[:detalle], recibo.cliente)
            partida = PartidaCuentaCobrarDivisa.create!(
              cabecera_factura: a[:factura], cliente: recibo.cliente, divisa: divisa,
              configuracion_moneda_extranjera: configuracion, configuracion_moneda_extranjera_version: configuracion.version,
              detalle_asiento_contable: detalle_gl, evento: 'cobro', lado: 'credito', fuente_tasa: 'valor_en_libros',
              divisa_codigo_snapshot: factura.divisa_codigo_snapshot, idempotency_key: "recibo_fx:#{recibo.id}:cxc:#{a[:detalle].id}",
              origen: recibo, origen_detalle: a[:detalle], revision: siguiente_revision_cobro(a[:factura]),
              fecha_operacion: recibo.fecha_equivalente.to_date, fecha_tasa: recibo.fecha_equivalente.to_date,
              importe_divisa: a[:importe], tasa_aplicada: a[:carrying], importe_funcional: a[:liberado]
            )
            a[:registro] = AplicacionReciboDivisa.create!(
              detalle_recibo: a[:detalle], recibos_ingreso: recibo, cabecera_factura: a[:factura],
              cliente: recibo.cliente, divisa: divisa, partida_cuenta_cobrar_divisa: partida,
              divisa_codigo_snapshot: factura.divisa_codigo_snapshot, fecha_operacion: recibo.fecha_equivalente.to_date,
              importe_aplicado_divisa: a[:importe], tasa_carrying_aplicada: a[:carrying], importe_funcional_liberado: a[:liberado],
              idempotency_key: "recibo_fx:#{recibo.id}:aplicacion:#{a[:detalle].id}"
            )
          end
          matriz.each do |fila|
            DistribucionTenderAplicacionDivisa.create!(
              recibos_ingreso: recibo, tender_recibo_divisa: fila[:tender], aplicacion_recibo_divisa: fila[:aplicacion][:registro],
              divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
              importe_tender_divisa: fila[:importe], importe_aplicado_divisa: fila[:importe],
              importe_funcional_recibido: fila[:recibido], importe_funcional_liberado: fila[:liberado],
              idempotency_key: "recibo_fx:#{recibo.id}:distribucion:#{fila[:tender].id}:#{fila[:aplicacion][:detalle].id}"
            )
          end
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

      # El borrador usa las mismas fuentes y cálculos del writer, sin guardar snapshots ni saldos.
      def previsualizar!(recibo:, pagos_fx:, distribuciones_fx: nil)
        FeatureGateMonedaExtranjera.asegurar_recibo_fx_habilitado!
        FeatureGateMonedaExtranjera.asegurar_partida_cxc_fx_habilitada!(evento: 'cobro')
        raise Error, 'La vista previa requiere un borrador de recibo.' unless recibo.is_a?(RecibosIngreso) && recibo.new_record?

        detalles = recibo.detalle_recibos.to_a
        pagos = recibo.metodos_de_pago.to_a
        facturas = CabeceraFactura.where(id: detalles.map(&:cabecera_factura_id)).index_by(&:id)
        plan = preparar!(recibo: recibo, detalles: detalles, pagos: pagos, pagos_fx: pagos_fx,
          distribuciones_fx: distribuciones_fx, facturas: facturas, persistir: false)
        propuesta!(recibo, detalles, pagos, plan, previsualizacion: true)
      rescue FeatureGateMonedaExtranjera::Error => error
        raise Error, error.message
      rescue KeyError, ArgumentError, TypeError, FloatDomainError
        raise Error, 'El borrador FX contiene datos inválidos.'
      end

      private

      def preparar!(recibo:, detalles:, pagos:, pagos_fx:, distribuciones_fx:, facturas:, persistir:)
        validar_operacion!(recibo, detalles, pagos, pagos_fx)
        factura = facturas.fetch(detalles.first.cabecera_factura_id)
        moneda = moneda_funcional!(factura)
        configuracion, politica = politica_recibo!(recibo.fecha_equivalente.to_date)
        divisa = divisa_fx!(factura)
        aplicaciones = detalles.map do |detalle|
          f = facturas.fetch(detalle.cabecera_factura_id)
          saldo = saldo_en_libros!(f, recibo.fecha_equivalente.to_date, bloquear: persistir)
          importe = decimal!(detalle.deposito, 'El importe aplicado').round(6, BigDecimal::ROUND_HALF_UP)
          raise Error, 'El cobro supera el saldo actual de una factura.' if importe > saldo[:divisa]
          liberado = if importe == saldo[:divisa].round(6, BigDecimal::ROUND_HALF_UP)
            saldo[:funcional].round(6, BigDecimal::ROUND_HALF_UP)
          else
            (importe / saldo[:divisa] * saldo[:funcional]).round(6, BigDecimal::ROUND_HALF_UP)
          end
          raise Error, 'El valor funcional liberado debe ser mayor que cero.' unless liberado.positive?
          { detalle: detalle, factura: f, importe: importe, liberado: liberado,
            carrying: (liberado / importe).round(10, BigDecimal::ROUND_HALF_UP) }
        end
        tenders = pagos.zip(Array(pagos_fx)).each_with_index.map do |(metodo, input), indice|
          tender = preparar_tender!(recibo, metodo, input, divisa, moneda, configuracion, politica, bloquear: persistir)
          if persistir
            tender.save!
          else
            tender.id = -1_000_000 - indice
          end
          tender
        end
        matriz = distribuir!(aplicaciones, tenders, distribuciones_fx)
        plantilla = plantilla_vigente!(recibo.fecha_equivalente.to_date)
        validar_roles_fx!(plantilla)
        { factura: factura, divisa: divisa, configuracion: configuracion, politica: politica,
          aplicaciones: aplicaciones, tenders: tenders, matriz: matriz, plantilla: plantilla }
      end

      def propuesta!(recibo, detalles, pagos, plan, previsualizacion: false)
        divisa, configuracion, politica, aplicaciones, tenders, matriz, plantilla = plan.values_at(
          :divisa, :configuracion, :politica, :aplicaciones, :tenders, :matriz, :plantilla)
        importe_recibido = tenders.sum(&:importe_funcional)
        importe_liberado = aplicaciones.sum { |a| a[:liberado] }
        # Cada cruce conserva el valor recibido y liberado después de asignar el residuo.
        # Separar los signos evita compensar ganancias de unas facturas con pérdidas de otras.
        ganancias = matriz.sum { |fila| [fila[:recibido] - fila[:liberado], 0.to_d].max }
        perdidas = matriz.sum { |fila| [fila[:liberado] - fila[:recibido], 0.to_d].max }
        diferencia = (importe_recibido - importe_liberado).round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'La diferencia FX no concilia con las distribuciones.' unless ganancias - perdidas == diferencia
        por_detalle = aplicaciones.to_h do |a|
          ["DetalleRecibo:#{a[:detalle].id}", { deposito: 0.to_d, mora: 0.to_d, valor_funcional_cxc_liberado: a[:liberado] }]
        end
        evidencia_detalle = aplicaciones.to_h do |a|
          [a[:detalle].id.to_s, evidencia_cxc(divisa, a[:importe], a[:carrying], recibo.fecha_equivalente.to_date)]
        end
        contexto = { recibo: recibo, recibo_fx: true, tercero: recibo.cliente, entidad: recibo.cliente,
          detalles: detalles, pagos: pagos, tenders_recibo_fx: tenders,
          configuracion_moneda_extranjera: configuracion, politica_moneda_extranjera: politica,
          evidencia_moneda_por_detalle: evidencia_detalle }
        if previsualizacion
          contexto.merge!(borrador_recibo: true, recibo_borrador: recibo, recibo_fx_borrador: true)
        end
        Contabilidad::AsientosAutomaticos::Generador.new.proponer(
          plantilla: plantilla, fecha: recibo.fecha_equivalente.to_date, evento_key: 'recibo_ingreso',
          origen_type: 'RecibosIngreso', origen_id: previsualizacion ? 'borrador' : recibo.id, revision: 1,
          importes: { total: recibo.total, valor_funcional_recibido: importe_recibido,
            diferencia_realizada: diferencia, ganancia_realizada: ganancias, perdida_realizada: perdidas, deposito: 0, mora: 0 },
          contexto: contexto, importes_por_detalle: por_detalle, conversion_factor: BigDecimal('1'),
          previsualizacion: previsualizacion
        )
      end

      def validar_operacion!(recibo, detalles, pagos, pagos_fx)
        raise Error, 'Indique aplicaciones y los datos FX de cada tender.' if detalles.empty? || pagos.empty? || Array(pagos_fx).length != pagos.length
        factura_base = detalles.first.cabecera_factura
        detalles.each do |detalle|
          factura = detalle.cabecera_factura
          unless factura&.tipo.to_s.casecmp('venta').zero? && factura.condicion.to_s.casecmp('crédito').zero? &&
              factura.estado? && factura.cliente_id.to_s == recibo.cliente_id.to_s && factura.divisa&.estado? &&
              !factura.divisa.is_principal && factura.divisa_id == factura_base.divisa_id &&
              factura.divisa_funcional_id == factura_base.divisa_funcional_id &&
              factura.divisa_codigo_snapshot.present? && factura.divisa_codigo_snapshot == factura_base.divisa_codigo_snapshot &&
              factura.divisa_funcional_codigo_snapshot == factura_base.divisa_funcional_codigo_snapshot
            raise Error, 'Las facturas FX deben ser ventas a crédito activas del mismo cliente y moneda.'
          end
          decimal!(detalle.deposito, 'El importe aplicado')
          raise Error, 'El cobro FX no admite mora.' unless decimal_no_negativo!(detalle.mora || 0, 'La mora').zero?
        end
        aplicado = detalles.sum { |d| decimal!(d.deposito, 'El importe aplicado').round(6) }
        recibido = pagos.sum { |p| decimal!(p.monto, 'El tender').round(6) }
        raise Error, 'El cobro FX no admite sobrepago, devuelta ni anticipos.' unless
          aplicado == recibido && aplicado == BigDecimal(recibo.total.to_s).round(6) && BigDecimal((recibo.devuelta || 0).to_s).zero?
        raise Error, 'Los tenders FX deben ser cheques, tarjetas o transferencias.' unless pagos.all? { |p| TENDER_PERMITIDOS.include?(p.forma_pago) }
        if recibo.persisted? && (recibo.tenders_recibo_divisas.exists? || recibo.aplicaciones_recibo_divisas.exists?)
          raise Error, 'El recibo ya tiene snapshots FX.'
        end
      end

      def distribuir!(aplicaciones, tenders, entradas)
        filas = if entradas.blank? && aplicaciones.one? && tenders.one?
          [{ aplicacion: aplicaciones.first, tender: tenders.first, importe: aplicaciones.first[:importe] }]
        else
          Array(entradas).map do |entrada|
            e = entrada.respond_to?(:to_unsafe_h) ? entrada.to_unsafe_h : entrada.to_h
            e = e.with_indifferent_access
            aplicacion = aplicaciones.find { |a| a[:factura].id.to_s == e[:cabecera_factura_id].to_s }
            indice = Integer(e[:metodo_pago_indice].to_s, 10) rescue nil
            tender = indice && indice >= 0 ? tenders[indice] : nil
            raise Error, 'La distribución referencia una factura o tender inválido.' unless aplicacion && tender
            importe = decimal!(e[:importe_divisa], 'El importe distribuido')
            raise Error, 'El importe distribuido admite seis decimales.' unless importe == importe.round(6)
            { aplicacion: aplicacion, tender: tender, importe: importe }
          end
        end
        claves = filas.map { |f| [f[:aplicacion][:factura].id, f[:tender].id] }
        raise Error, 'Indique una sola distribución por factura y tender.' if filas.empty? || claves.uniq.length != claves.length
        aplicaciones.each do |a|
          grupo = filas.select { |f| f[:aplicacion] == a }
          raise Error, 'La distribución no cubre exactamente una aplicación.' unless grupo.sum { |f| f[:importe] } == a[:importe]
          acumulado = 0.to_d
          grupo.each_with_index do |f, i|
            f[:liberado] = if i == grupo.length - 1
              a[:liberado] - acumulado
            else
              (f[:importe] * a[:carrying]).round(6, BigDecimal::ROUND_HALF_UP)
            end
            acumulado += f[:liberado]
          end
        end
        tenders.each do |t|
          grupo = filas.select { |f| f[:tender] == t }
          raise Error, 'La distribución no cubre exactamente un tender.' unless grupo.sum { |f| f[:importe] } == t.importe_divisa
          acumulado = 0.to_d
          grupo.each_with_index do |f, i|
            f[:recibido] = if i == grupo.length - 1
              t.importe_funcional - acumulado
            else
              (f[:importe] * t.tasa_aplicada).round(6, BigDecimal::ROUND_HALF_UP)
            end
            acumulado += f[:recibido]
            raise Error, 'Una distribución redondea a cero o a un importe negativo.' unless f[:recibido].positive? && f[:liberado].positive?
          end
        end
        filas
      rescue ArgumentError, TypeError, NoMethodError
        raise Error, 'La distribución FX no es válida.'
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
        raise Error, 'La divisa actual ya no coincide con el snapshot de la factura.' unless
          codigo_divisa(divisa).to_s == factura.divisa_codigo_snapshot.to_s
        divisa
      end

      def saldo_en_libros!(factura, fecha, bloquear: true)
        partidas = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura.id)
          .where('fecha_operacion <= ?', fecha).order(:fecha_operacion, :id)
        partidas = partidas.lock if bloquear
        partidas = partidas.to_a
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

      def preparar_tender!(recibo, metodo, input, divisa, moneda, configuracion, politica, bloquear: true)
        attrs = input.respond_to?(:to_h) ? input.to_h.symbolize_keys : {}
        raise Error, 'La divisa del tender debe coincidir con la factura FX.' unless attrs[:divisa_id].to_s == divisa.id.to_s
        bancos = CuentaBancaria.includes(:divisa, :cuenta_contable)
        bancos = bancos.lock if bloquear
        banco = bancos.find_by(id: attrs[:cuenta_bancaria_id])
        unless banco&.estado? && banco.divisa_id.to_s == divisa.id.to_s && banco.cuenta_contable&.estado? &&
            banco.cuenta_contable.is_control == false && banco.cuenta_contable.tipo == 'R' &&
            banco.cuenta_contable.origen == 'D' && banco.cuenta_contable.grupo_cuenta&.grupo.to_i == 1 &&
            banco.cuenta_contable.cuenta_control&.estado? && banco.cuenta_contable.cuenta_control.is_control &&
            banco.cuenta_contable.cuenta_control.grupo_cuenta_id == banco.cuenta_contable.grupo_cuenta_id
          raise Error, 'Seleccione una cuenta bancaria activa en la misma divisa del tender.'
        end
        tasa, tasa_id = tasa_tender!(attrs, metodo, divisa, recibo.fecha_equivalente.to_date, politica)
        importe = BigDecimal(metodo.monto.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        funcional = (importe * tasa).round(6, BigDecimal::ROUND_HALF_UP)
        codigo = codigo_divisa(divisa)
        funcional_codigo = codigo_divisa(moneda)
        TenderReciboDivisa.new(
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

      def detalle_cxc_asiento!(asiento, detalle, cliente)
        detalles = asiento.detalles_asientos_contables.where(rol_contable: 'cuenta_por_cobrar',
          tercero_type: 'Cliente', tercero_id: cliente.id, origen_type: 'RecibosIngreso',
          origen_detalle_type: 'DetalleRecibo', origen_detalle_id: detalle.id).to_a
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
