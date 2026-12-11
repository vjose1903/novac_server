require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class Previsualizador
      TIPOS_VENTA = %w[
        factura_sin_comprobante factura_de_credito_fiscal factura_de_consumo venta_contado venta_credito
      ].freeze
      TIPOS_COMPRA = %w[
        compra comprobante_compras registro_unico_ingreso gastos_menores regimenes_especiales
        gubernamental comprobante_de_exportaciones comprobante_pagos_al_exterior
      ].freeze

      def initialize(generador: Generador.new)
        @generador = generador
      end

      def previsualizar(plantilla:, factura:, evento_key_override: nil, importes_por_detalle: {})
        evento_key = evento_key_override || evento_key_para!(factura)
        if evento_key_override == 'factura_venta_costo_ventas' && !%w[factura_venta_credito factura_venta_contado].include?(evento_key_para!(factura))
          raise ReglaIncompletaError, ['El costo de ventas solo se previsualiza para facturas de venta normales.']
        end
        unless plantilla.key == evento_key
          raise ReglaIncompletaError, ["La plantilla #{plantilla.key} no corresponde al evento #{evento_key} de la factura."]
        end

        fecha = factura.fecha_equivalente&.to_date
        raise ReglaIncompletaError, ['La factura no tiene una fecha equivalente persistida válida.'] unless fecha
        importes_fx = nil
        importes_por_detalle_fx = {}
        es_venta_fx = evento_key == 'factura_venta_credito' &&
          Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new.venta_fx?(factura)
        if es_venta_fx
          raise ReglaIncompletaError, ['Las ventas FX de contado permanecen bloqueadas hasta completar los tenders en moneda extranjera.'] unless evento_key == 'factura_venta_credito'
          begin
            Contabilidad::MonedaExtranjera::TasaFacturaVenta.new.validar_snapshot!(factura: factura)
            importes_fx = Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new
            importes_por_detalle_fx = importes_fx.importes_por_detalle(factura)
            importes_fx = importes_fx.importes_documento(factura)
          rescue Contabilidad::MonedaExtranjera::ImportesFacturaVenta::Error,
            Contabilidad::MonedaExtranjera::TasaFacturaVenta::Error => error
            raise ReglaIncompletaError, [error.message]
          end
        end
        factor_conversion = evento_key == 'factura_venta_costo_ventas' ? BigDecimal('1') : factor_conversion_para!(factura, evento_key, fecha)

        tercero = evento_key.start_with?('factura_venta') ? factura.cliente : factura.suplidor
        requiere_tercero = %w[factura_venta_credito factura_compra factura_compra_contado_efectivo factura_compra_credito_extranjera].include?(evento_key)
        if requiere_tercero && !tercero&.persisted?
          raise ReglaIncompletaError, [evento_key == 'factura_venta_credito' ? 'La factura de venta a crédito debe tener un cliente persistido.' : 'La factura de compra debe tener un suplidor persistido.']
        end

        detalles = factura.detalle_facturas.includes(:articulo).to_a
        validar_importes_persistidos!(factura, detalles)
        detalles_por_id = detalles.index_by { |detalle| detalle.id.to_s }
        periodo = estado_periodo(fecha)
        propuesta = @generador.proponer(
          plantilla: plantilla,
          fecha: fecha,
          evento_key: evento_key,
          origen_type: 'CabeceraFactura',
          origen_id: factura.id,
          revision: 1,
          conversion_factor: factor_conversion,
          importes_por_detalle: es_venta_fx ? importes_por_detalle_fx : importes_por_detalle,
          importes: {
            total: es_venta_fx ? importes_fx[:total] : factura.total_factura,
            itbis: es_venta_fx ? importes_fx[:itbis] : factura.itbis,
            descuento_valor: es_venta_fx ? importes_fx[:descuento_valor] : factura.descuento
          },
          contexto: {
            tercero: tercero, entidad: tercero, detalles: detalles, pagos: factura.metodos_de_pago.to_a,
            factura_fx: es_venta_fx ? factura : nil
          },
          previsualizacion: true
        )

        bloqueos = []
        unless plantilla.estado && plantilla.publicada_at.present?
          bloqueos << 'La plantilla está en borrador o inactiva; debe publicarse antes de contabilizar.'
        end
        bloqueos << periodo[:mensaje] unless periodo[:abierto]
        bloqueo = bloqueos.any? ? bloqueos.join(' ') : nil
        {
          plantilla: {
            id: plantilla.id,
            key: plantilla.key,
            version: plantilla.version,
            estado: plantilla.estado,
            publicada_at: plantilla.publicada_at
          },
          documento: {
            id: factura.id,
            tipo: factura.tipo,
            tipo_factura: factura.tipo_factura.key,
            fecha_equivalente: fecha,
            total: decimal(factura.total_factura),
            itbis: decimal(factura.itbis),
            descuento: decimal(factura.descuento),
            tercero: tercero && { type: tercero.class.base_class.name, id: tercero.id, nombre: nombre_tercero(tercero) },
            pagos: factura.metodos_de_pago.order(:id).map { |pago| { forma_pago: pago.forma_pago, monto: decimal(pago.monto) } }
          },
          conversion: {
            moneda_funcional_factor: decimal(es_venta_fx ? factura.tasa_aplicada : factor_conversion),
            moneda_contabilizacion_factor: decimal(factor_conversion),
            divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
            tasa_cambio_id: factura.tasa_cambio_id,
            tasa_fecha_aplicada: factura.tasa_fecha_aplicada
          },
          periodo: periodo.except(:mensaje),
          puede_contabilizar: bloqueo.nil?,
          bloqueo: bloqueo,
          lineas: propuesta[:lineas].map { |linea| serializar_linea(linea, detalles_por_id) },
          total_debito: decimal(propuesta[:total_debito]),
          total_credito: decimal(propuesta[:total_credito])
        }
      end

      def previsualizar_recibo(plantilla:, recibo:)
        unless plantilla.key == 'recibo_ingreso'
          raise ReglaIncompletaError, ['La plantilla seleccionada no corresponde a un recibo de ingreso.']
        end
        unless recibo.is_a?(RecibosIngreso) && recibo.persisted? && recibo.estado
          raise ReglaIncompletaError, ['La previsualización requiere un recibo de ingreso activo y persistido.']
        end

        fecha = recibo.fecha_equivalente&.to_date
        raise ReglaIncompletaError, ['El recibo no tiene una fecha equivalente persistida válida.'] unless fecha
        cliente = recibo.cliente
        detalles = recibo.detalle_recibos.includes(:cabecera_factura).order(:id).to_a
        pagos = recibo.metodos_de_pago.order(:id).to_a
        periodo = estado_periodo(fecha)
        propuesta = @generador.proponer(
          plantilla: plantilla,
          fecha: fecha,
          evento_key: 'recibo_ingreso',
          origen_type: 'RecibosIngreso',
          origen_id: recibo.id,
          revision: 1,
          importes: { total: recibo.total },
          contexto: { tercero: cliente, entidad: cliente, detalles: detalles, pagos: pagos },
          previsualizacion: true
        )

        bloqueos = []
        unless plantilla.estado && plantilla.publicada_at.present?
          bloqueos << 'La plantilla está en borrador o inactiva; debe publicarse antes de contabilizar.'
        end
        bloqueos << periodo[:mensaje] unless periodo[:abierto]
        bloqueo = bloqueos.any? ? bloqueos.join(' ') : nil
        {
          plantilla: {
            id: plantilla.id,
            key: plantilla.key,
            version: plantilla.version,
            estado: plantilla.estado,
            publicada_at: plantilla.publicada_at
          },
          documento: {
            id: recibo.id,
            tipo: 'recibo_ingreso',
            tipo_factura: recibo.tipo_factura&.descripcion,
            fecha_equivalente: fecha,
            total: decimal(recibo.total),
            itbis: nil,
            descuento: nil,
            tercero: cliente && { type: cliente.class.base_class.name, id: cliente.id, nombre: nombre_tercero(cliente) },
            pagos: pagos.map { |pago| { forma_pago: pago.forma_pago, monto: decimal(pago.monto) } }
          },
          conversion: { moneda_funcional_factor: decimal(BigDecimal('1')) },
          periodo: periodo.except(:mensaje),
          puede_contabilizar: bloqueo.nil?,
          bloqueo: bloqueo,
          lineas: propuesta[:lineas].map { |linea| serializar_linea_recibo(linea, detalles.index_by { |detalle| detalle.id.to_s }) },
          total_debito: decimal(propuesta[:total_debito]),
          total_credito: decimal(propuesta[:total_credito])
        }
      end

      def previsualizar_borrador_recibo(plantilla:, atributos:, fecha:)
        raise ReglaIncompletaError, ['La plantilla seleccionada no corresponde a un recibo de ingreso.'] unless plantilla&.key == 'recibo_ingreso'
        raise ReglaIncompletaError, ['La plantilla de recibo debe estar publicada y activa.'] unless plantilla.estado && plantilla.publicada_at.present?

        cliente = Cliente.find_by(id: atributos[:cliente_id])
        raise ReglaIncompletaError, ['Debe seleccionar un cliente activo para previsualizar el recibo.'] unless cliente&.persisted? && cliente.estado

        detalles_payload = Array(atributos[:detalle_recibos])
        raise ReglaIncompletaError, ['Seleccione al menos una factura para previsualizar el recibo.'] if detalles_payload.empty?
        factura_ids = detalles_payload.map { |detalle| detalle[:cabecera_factura_id].to_s }
        unless factura_ids.all? { |id| id.match?(/\A\d+\z/) } && factura_ids.uniq.length == factura_ids.length
          raise ReglaIncompletaError, ['Las facturas aplicadas deben tener IDs válidos y no repetirse.']
        end

        facturas = CabeceraFactura.where(id: factura_ids).includes(:tipo_factura).index_by { |factura| factura.id.to_s }
        raise ReglaIncompletaError, ['No se encontraron todas las facturas seleccionadas.'] unless facturas.size == factura_ids.size

        fecha_efectiva = fecha.to_date
        recibo = RecibosIngreso.new(
          cliente: cliente,
          tipo_factura: TipoFacturaManagement.get_by_key(TiposFacturasKey.recibo_ingreso),
          fecha_equivalente: fecha,
          bruto: decimal_entrada!(atributos[:bruto], 'bruto'),
          mora: decimal_entrada!(atributos[:mora], 'mora'),
          total: decimal_entrada!(atributos[:total], 'total'),
          devuelta: decimal_entrada!(atributos[:devuelta] || 0, 'devuelta'),
          forma_pago: atributos[:forma_pago],
          estado: true
        )
        raise ReglaIncompletaError, ['No se encontró el tipo de factura de recibo de ingreso.'] unless recibo.tipo_factura

        detalles = detalles_payload.each_with_index.map do |attrs, index|
          factura = facturas.fetch(attrs[:cabecera_factura_id].to_s)
          unless factura.estado && factura.tipo.to_s.downcase == 'venta' && factura.cliente_id.to_s == cliente.id.to_s
            raise ReglaIncompletaError, ['Cada factura aplicada debe estar activa y pertenecer al cliente seleccionado.']
          end

          deposito = decimal_entrada!(attrs[:deposito] || 0, 'depósito')
          mora = decimal_entrada!(attrs[:mora] || 0, 'mora de aplicación')
          detalle = DetalleRecibo.new(
            id: -(index + 1),
            recibos_ingreso: recibo,
            cabecera_factura: factura,
            deposito: deposito,
            mora: mora,
            pago_total: attrs[:pago_total] == true || attrs[:pago_total].to_s == 'true',
            descripcion: attrs[:descripcion].to_s,
            pago_a_tiempo: attrs[:pago_a_tiempo] == true || attrs[:pago_a_tiempo].to_s == 'true',
            balance_anterior_factura: factura.balance
          )
          recibo.detalle_recibos << detalle
          detalle
        end

        pagos = MetodoDePago.normalizar(atributos[:metodos_de_pago], recibo.total, recibo.forma_pago).map do |pago|
          MetodoDePago.new(forma_pago: pago[:forma_pago], monto: pago[:monto], metodo_de_pago_able: recibo)
        end
        unless pagos.sum { |pago| BigDecimal(pago.monto.to_s) }.round(2) == BigDecimal(recibo.total.to_s).round(2)
          raise ReglaIncompletaError, ['Los métodos de pago deben coincidir exactamente con el total del recibo.']
        end

        bloquear_preview_fx_incompleto!(
          facturas: facturas.values,
          detalles: detalles_payload,
          pagos: Array(atributos[:metodos_de_pago]),
          fecha: fecha_efectiva,
          total: recibo.total,
          mora: recibo.mora,
          devuelta: recibo.devuelta
        )

        recibo.metodos_de_pago = pagos
        periodo = estado_periodo(fecha_efectiva)
        detalles_por_id = detalles.index_by { |detalle| detalle.id.to_s }
        propuesta = @generador.proponer(
          plantilla: plantilla,
          fecha: fecha_efectiva,
          evento_key: 'recibo_ingreso',
          origen_type: 'RecibosIngreso',
          origen_id: 'borrador',
          revision: 1,
          importes: { total: recibo.total },
          contexto: { tercero: cliente, entidad: cliente, detalles: detalles, pagos: pagos, recibo_borrador: recibo, borrador_recibo: true },
          previsualizacion: true
        )

        bloqueo = periodo[:abierto] ? nil : periodo[:mensaje]
        {
          plantilla: {
            id: plantilla.id,
            key: plantilla.key,
            version: plantilla.version,
            estado: plantilla.estado,
            publicada_at: plantilla.publicada_at
          },
          documento: {
            id: nil,
            tipo: 'recibo_ingreso',
            tipo_factura: recibo.tipo_factura.descripcion,
            fecha_equivalente: fecha_efectiva,
            total: decimal(recibo.total),
            itbis: nil,
            descuento: nil,
            tercero: { type: cliente.class.base_class.name, id: cliente.id, nombre: nombre_tercero(cliente) },
            pagos: pagos.map { |pago| { forma_pago: pago.forma_pago, monto: decimal(pago.monto) } }
          },
          conversion: { moneda_funcional_factor: decimal(BigDecimal('1')) },
          periodo: periodo.except(:mensaje),
          puede_contabilizar: bloqueo.nil?,
          bloqueo: bloqueo,
          lineas: propuesta[:lineas].map { |linea| serializar_linea_recibo(linea, detalles_por_id) },
          total_debito: decimal(propuesta[:total_debito]),
          total_credito: decimal(propuesta[:total_credito])
        }
      rescue ArgumentError, TypeError, FloatDomainError => error
        raise ReglaIncompletaError, [error.message.presence || 'El borrador contiene valores no válidos.']
      end

      def evento_key_para!(factura)
        unless factura.is_a?(CabeceraFactura) && factura.persisted? && factura.id.present?
          raise ReglaIncompletaError, ['La previsualización requiere una factura persistida.']
        end
        unless factura.estado && !factura.is_nota
          raise ReglaIncompletaError, ['Solo se pueden previsualizar facturas activas que no sean notas.']
        end
        if factura.is_adelantada? || factura.pre_factura.present?
          raise ReglaIncompletaError, ['Las facturas adelantadas y prefacturas requieren sus propios eventos contables.']
        end
        tipo = factura.tipo.to_s.downcase
        tipo_key = factura.tipo_factura&.key.to_s
        if tipo == 'venta' && TIPOS_VENTA.include?(tipo_key)
          case factura.condicion.to_s.downcase
          when 'crédito' then 'factura_venta_credito'
          when 'contado' then 'factura_venta_contado'
          else raise ReglaIncompletaError, ['La factura de venta debe ser de crédito o contado para contabilizarse.']
          end
        elsif tipo == 'compra' && TIPOS_COMPRA.include?(tipo_key)
          if factura.condicion.to_s.casecmp('Crédito').zero?
            return factura.divisa&.is_principal == true ? 'factura_compra' : 'factura_compra_credito_extranjera'
          end
          return 'factura_compra_contado_efectivo' if compra_contado_efectivo?(factura)

          raise ReglaIncompletaError, ['La previsualización de compras solo está disponible para crédito local, crédito extranjero o contado local pagado íntegramente en efectivo.']
        else
          raise ReglaIncompletaError, ['El documento no corresponde a una factura de venta o compra contabilizable. Cotizaciones, pre-facturas, notas y devoluciones requieren su propio flujo.']
        end
      end

      def compra_contado_efectivo?(factura)
        factura.condicion.to_s.casecmp('Contado').zero? &&
          factura.divisa&.is_principal == true &&
          MetodoDePago.contado_en_efectivo_completo?(factura.metodos_de_pago.reload, factura.total_factura)
      end

      def factor_conversion_para!(factura, evento_key, fecha)
        return BigDecimal('1') if evento_key == 'factura_venta_costo_ventas'

        if evento_key.start_with?('factura_venta')
          if Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new.venta_fx?(factura)
            raise ReglaIncompletaError, ['La contabilización de ventas FX solo está integrada para crédito en esta etapa.'] unless evento_key == 'factura_venta_credito'
            Contabilidad::MonedaExtranjera::TasaFacturaVenta.new.validar_snapshot!(factura: factura)
            return BigDecimal('1')
          end
          if factura.tasa_aplicada.present? && factura.tasa_aplicada.to_d != BigDecimal('1')
            raise ReglaIncompletaError, ['La venta funcional debe conservar tasa igual a 1.']
          end
          return BigDecimal('1')
        end
        return BigDecimal('1') unless evento_key.start_with?('factura_compra')

        divisa = factura.divisa
        raise ReglaIncompletaError, ['La compra no conserva una divisa histórica activa.'] unless divisa&.estado

        if evento_key == 'factura_compra_credito_extranjera'
          unless factura.condicion.to_s.casecmp('Crédito').zero? && !divisa.is_principal
            raise ReglaIncompletaError, ['La regla extranjera solo aplica a compras a crédito en una divisa no principal.']
          end

          tasa = decimal_tasa!(factura.tasa_aplicada)
          unless factura.tasa_cambio_id.present? && factura.tasa_fecha_aplicada&.to_date == fecha && factura.divisa_codigo_snapshot.present?
            raise ReglaIncompletaError, ['La compra extranjera no conserva su divisa, fecha y tasa histórica completas.']
          end
          tasa
        else
          unless divisa.is_principal && factura.tasa_aplicada.to_d == BigDecimal('1')
            raise ReglaIncompletaError, ['La compra local debe conservar moneda principal y tasa histórica igual a 1.']
          end
          BigDecimal('1')
        end
      end

      def decimal_tasa!(value)
        tasa = BigDecimal(value.to_s)
        raise ReglaIncompletaError, ['La tasa histórica de la compra extranjera debe ser finita y mayor que cero.'] unless tasa.finite? && tasa.positive?

        tasa
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['La compra extranjera no conserva una tasa histórica válida.']
      end

      private

      def validar_importes_persistidos!(factura, detalles)
        atributos = factura.attributes.merge(
          detalle_facturas: detalles.map(&:attributes)
        )
        resultado = CabeceraFactura.send(:validar_consistencia_importes, atributos)
        return if resultado.status_valid

        raise ReglaIncompletaError, resultado.get_msgs
      end

      def bloquear_preview_fx_incompleto!(facturas:, detalles:, pagos:, fecha:, total:, mora:, devuelta:)
        facturas_fx = facturas.select { |factura| factura.divisa.present? && factura.divisa.is_principal == false }
        return if facturas_fx.empty?

        unless facturas.length == 1 && facturas_fx.one? && detalles.length == 1 && pagos.length == 1 &&
            BigDecimal((mora || 0).to_s).zero? && BigDecimal((devuelta || 0).to_s).zero?
          raise ReglaIncompletaError, ['El primer alcance de recibos FX admite una factura y un tender de la misma divisa, sin mora, sobrepago, anticipo ni pago mixto.']
        end

        factura = facturas_fx.first
        detalle = detalles.first
        pago = pagos.first
        unless %w[Cheque Tarjeta Transferencia].include?(campo(pago, :forma_pago).to_s)
          raise ReglaIncompletaError, ['El primer alcance de recibos FX requiere Cheque, Tarjeta o Transferencia; efectivo requiere una cuenta de caja por divisa, aún no configurada.']
        end
        pago_divisa_id = campo(pago, :divisa_id)
        banco_id = campo(pago, :cuenta_bancaria_id)
        raise ReglaIncompletaError, ['El tender debe usar la misma divisa extranjera de la factura.'] unless pago_divisa_id.to_s == factura.divisa_id.to_s
        raise ReglaIncompletaError, ['Seleccione una cuenta bancaria receptora activa para el tender FX.'] unless banco_id.to_s.match?(/\A\d+\z/)

        banco = CuentaBancaria.includes(:divisa, :cuenta_contable).where(estado: true).find_by(id: banco_id.to_i)
        unless banco && banco.divisa_id.to_s == factura.divisa_id.to_s && banco.cuenta_contable_id.present?
          raise ReglaIncompletaError, ['La cuenta bancaria receptora debe estar activa, usar la misma divisa de la factura y tener cuenta contable.']
        end
        cuenta = banco.cuenta_contable
        control = cuenta&.cuenta_control
        unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
            cuenta.grupo_cuenta&.grupo.to_i == 1 && control&.estado? && control.is_control == true &&
            control.grupo_cuenta_id == cuenta.grupo_cuenta_id
          raise ReglaIncompletaError, ['La cuenta contable bancaria debe ser un auxiliar activo de activo con control vigente.']
        end

        deposito = BigDecimal((campo(detalle, :deposito) || 0).to_s).round(6, BigDecimal::ROUND_HALF_UP)
        mora_detalle = BigDecimal((campo(detalle, :mora) || 0).to_s)
        monto_pago = BigDecimal((campo(pago, :monto) || 0).to_s).round(6, BigDecimal::ROUND_HALF_UP)
        total_fx = BigDecimal(total.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        raise ReglaIncompletaError, ['El primer alcance FX no admite mora y el tender debe cubrir exactamente el depósito y total, sin excedente.'] unless
          mora_detalle.zero? && deposito.positive? && deposito == monto_pago && deposito == total_fx

        fecha = fecha.to_date
        configuracion = ::ConfiguracionMonedaExtranjera.includes(:politicas_monedas_extranjeras)
          .where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha)
          .order(vigente_desde: :desc, version: :desc).first
        politica = configuracion&.politicas_monedas_extranjeras&.find { |item| item.evento_key == 'recibo_ingreso' }
        raise ReglaIncompletaError, ['No hay política FX de recibos publicada y vigente para la fecha de operación.'] unless politica

        if politica.fuente_tasa == 'tasa_cambio_por_fecha'
          tasas = TasaCambio.where(divisa_id: factura.divisa_id, fecha_equivalente: fecha).limit(2).to_a
          raise ReglaIncompletaError, ['Debe existir una única tasa registrada para la divisa y fecha del recibo.'] unless tasas.one?
          tasa_registrada = BigDecimal(tasas.first.valor.to_s)
          raise ReglaIncompletaError, ['La tasa histórica del recibo debe ser finita y positiva.'] unless tasa_registrada.finite? && tasa_registrada.positive?
          tasa_enviada = campo(pago, :tasa_aplicada)
          if tasa_enviada.present? && BigDecimal(tasa_enviada.to_s).round(10, BigDecimal::ROUND_HALF_UP) != tasa_registrada.round(10, BigDecimal::ROUND_HALF_UP)
            raise ReglaIncompletaError, ['La tasa enviada no coincide con la tasa histórica configurada para el recibo.']
          end
        elsif politica.fuente_tasa == 'captura_manual'
          tasa = BigDecimal(campo(pago, :tasa_aplicada).to_s)
          raise ReglaIncompletaError, ['Capture una tasa manual positiva con hasta 10 decimales y no envíe una referencia a tasa de catálogo.'] unless
            tasa.finite? && tasa.positive? && tasa.round(10, BigDecimal::ROUND_HALF_UP) == tasa && campo(pago, :tasa_cambio_id).blank?
        end

        raise ReglaIncompletaError, ['La captura FX fue validada, pero la contabilización del recibo permanece bloqueada hasta completar writer, ledger y reversa compensatoria.']
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['La captura del tender FX contiene una tasa o importe no válido.']
      end

      def campo(objeto, key)
        return objeto[key] || objeto[key.to_s] if objeto.respond_to?(:key?)

        nil
      end

      def estado_periodo(fecha)
        periodos = PeriodoFiscal.where(estado: true, is_open: true)
          .where('fecha_inicio <= ? AND fecha_cierre >= ?', fecha, fecha).to_a

        return { id: nil, estado: 'sin_periodo_abierto', abierto: false, mensaje: 'No hay un período fiscal abierto para la fecha de la factura.' } if periodos.empty?
        return { id: nil, estado: 'periodos_ambiguos', abierto: false, mensaje: 'Hay más de un período fiscal abierto para la fecha de la factura.' } if periodos.length > 1

        periodo = periodos.first
        detalle = periodo.detalle_periodo_fiscal
        mes = Mes::Label.byNumber(fecha.month)
        abierto = periodo.fecha_inicio.year == fecha.year && detalle && detalle[mes] == true
        {
          id: periodo.id,
          fecha_inicio: periodo.fecha_inicio,
          fecha_cierre: periodo.fecha_cierre,
          mes: mes.to_s,
          estado: abierto ? 'abierto' : 'mes_cerrado',
          abierto: !!abierto,
          mensaje: abierto ? nil : "El mes #{mes} está cerrado para la fecha de la factura."
        }
      end

      def serializar_linea(linea, detalles_por_id)
        cuenta = CuentaContable.find(linea[:cuenta_contable_auxiliar_id])
        detalle = detalles_por_id[linea[:origen_detalle_id].to_s] if linea[:origen_detalle_id].present?
        {
          orden: linea[:orden],
          concepto: linea[:concepto],
          lado: linea[:valor_debito].present? ? 'debito' : 'credito',
          cuenta_contable_id: cuenta.id,
          codigo: cuenta.codigo,
          descripcion: cuenta.descripcion,
          valor_debito: decimal(linea[:valor_debito]),
          valor_credito: decimal(linea[:valor_credito]),
          cuenta_comun: linea[:cuenta_comun],
          forma_pago: linea[:forma_pago],
          rol_contable: linea[:rol_contable],
          tercero_type: linea[:tercero_type],
          tercero_id: linea[:tercero_id],
          entidad_type: linea[:entidad_type],
          entidad_id: linea[:entidad_id],
          origen_detalle_type: linea[:origen_detalle_type],
          origen_detalle_id: linea[:origen_detalle_id],
          origen_detalle: detalle && {
            id: detalle.id,
            articulo_id: detalle.articulo_id,
            articulo: detalle.articulo.nombre,
            cantidad: decimal(detalle.cantidad),
            total: decimal(detalle.total),
            devuelto: !!detalle.is_devuelto,
            defectuoso: !!detalle.is_defectuoso
          }
        }
      end

      def serializar_linea_recibo(linea, detalles_por_id)
        cuenta = CuentaContable.find(linea[:cuenta_contable_auxiliar_id])
        detalle = detalles_por_id[linea[:origen_detalle_id].to_s] if linea[:origen_detalle_id].present?
        factura = detalle&.cabecera_factura
        {
          orden: linea[:orden],
          concepto: linea[:concepto],
          lado: linea[:valor_debito].present? ? 'debito' : 'credito',
          cuenta_contable_id: cuenta.id,
          codigo: cuenta.codigo,
          descripcion: cuenta.descripcion,
          valor_debito: decimal(linea[:valor_debito]),
          valor_credito: decimal(linea[:valor_credito]),
          cuenta_comun: linea[:cuenta_comun],
          forma_pago: linea[:forma_pago],
          rol_contable: linea[:rol_contable],
          tercero_type: linea[:tercero_type],
          tercero_id: linea[:tercero_id],
          entidad_type: linea[:entidad_type],
          entidad_id: linea[:entidad_id],
          origen_detalle_type: linea[:origen_detalle_type],
          origen_detalle_id: detalle&.persisted? ? linea[:origen_detalle_id] : nil,
          origen_detalle: detalle && {
            id: detalle.persisted? ? detalle.id : nil,
            factura_id: factura&.id,
            factura: factura&.numero_comprobante,
            deposito: decimal(detalle.deposito),
            mora: decimal(detalle.mora)
          }
        }
      end

      def decimal(value)
        value.nil? ? nil : BigDecimal(value.to_s).to_s('F')
      end

      def decimal_entrada!(value, nombre)
        monto = BigDecimal(value.to_s)
        raise ReglaIncompletaError, ["El importe #{nombre} debe ser finito y no negativo."] unless monto.finite? && !monto.negative?

        monto.round(2)
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ["El importe #{nombre} no es válido."]
      end

      def nombre_tercero(tercero)
        tercero.respond_to?(:nombre_completo) ? tercero.nombre_completo : tercero.nombre
      end
    end
  end
end
