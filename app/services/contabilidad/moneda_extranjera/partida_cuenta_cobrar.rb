module Contabilidad
  module MonedaExtranjera
    class PartidaCuentaCobrar
      class Error < StandardError; end

      def registrar_factura!(factura:)
        FeatureGateMonedaExtranjera.asegurar_partida_cxc_fx_habilitada!(evento: 'factura')
        validar_factura!(factura)

        clave = "factura_cxc_fx:#{factura.id}:factura:1"
        existente = PartidaCuentaCobrarDivisa.find_by(idempotency_key: clave)
        return validar_reintento!(existente, factura) if existente

        detalle_gl = detalle_gl_cxc!(factura)
        asiento = detalle_gl.cabeza_asiento_contable
        contabilizacion = ContabilizacionAutomatica.find_by(
          cabeza_asiento_contable_id: asiento.id,
          evento_key: 'factura_venta_credito',
          origen_type: 'CabeceraFactura',
          origen_id: factura.id,
          estado: 'procesada'
        )
        raise Error, 'La factura extranjera no tiene una contabilización automática de CxC procesada.' unless contabilizacion

        partida = PartidaCuentaCobrarDivisa.create!(
          cabecera_factura: factura,
          cliente: factura.cliente,
          divisa: factura.divisa,
          tasa_cambio_id: factura.tasa_cambio_id,
          configuracion_moneda_extranjera_id: factura.configuracion_moneda_extranjera_id,
          detalle_asiento_contable: detalle_gl,
          evento: 'factura',
          lado: 'debito',
          fuente_tasa: factura.fuente_tasa_fx,
          divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
          idempotency_key: clave,
          origen: factura,
          configuracion_moneda_extranjera_version: factura.configuracion_moneda_extranjera_version,
          revision: 1,
          fecha_operacion: factura.fecha_equivalente.to_date,
          fecha_tasa: factura.tasa_fecha_aplicada,
          importe_divisa: factura.total_divisa_decimal,
          tasa_aplicada: factura.tasa_aplicada,
          importe_funcional: factura.total_funcional_decimal
        )
        partida
      rescue ActiveRecord::RecordNotUnique
        existente = PartidaCuentaCobrarDivisa.find_by(idempotency_key: clave)
        return validar_reintento!(existente, factura) if existente

        raise Error, 'La partida inicial de CxC FX entró en conflicto con otra escritura.'
      rescue ActiveRecord::RecordInvalid => error
        raise Error, error.record.errors.full_messages.join(' ')
      rescue FeatureGateMonedaExtranjera::Error => error
        raise Error, error.message
      end

      private

      def validar_factura!(factura)
        raise Error, 'La partida inicial CxC FX solo admite factura de venta a crédito.' unless
          factura&.tipo.to_s.casecmp('venta').zero? && factura.condicion.to_s.casecmp('crédito').zero? &&
            factura.cliente_id.present? && ImportesFacturaVenta.new.venta_fx_snapshot_completo?(factura)

        TasaFacturaVenta.new.validar_snapshot!(factura: factura)
        ImportesFacturaVenta.new.importes_documento(factura)
      rescue TasaFacturaVenta::Error, ImportesFacturaVenta::Error => error
        raise Error, error.message
      end

      def detalle_gl_cxc!(factura)
        detalles = DetalleAsientoContable.joins(cabeza_asiento_contable: :contabilizacion_automatica)
          .where(contabilizaciones_automaticas: {
            evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
            origen_id: factura.id, estado: 'procesada'
          })
          .where(rol_contable: 'cuenta_por_cobrar', tercero_type: 'Cliente', tercero_id: factura.cliente_id)
          .where(origen_type: 'CabeceraFactura', origen_id: factura.id)
          .limit(2).to_a
        raise Error, 'Debe existir exactamente una línea GL de CxC vinculada a la factura y al cliente.' unless detalles.one?

        detalle = detalles.first
        debito = BigDecimal((detalle.valor_debito || 0).to_s).round(6, BigDecimal::ROUND_HALF_UP)
        credito = BigDecimal((detalle.valor_credito || 0).to_s).round(6, BigDecimal::ROUND_HALF_UP)
        esperado = BigDecimal(factura.total_funcional_decimal.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'La línea GL de CxC no es un débito igual al total funcional de la factura.' unless debito == esperado && credito.zero?
        raise Error, 'La línea GL de CxC no conserva una cuenta auxiliar activa.' unless detalle.cuenta_contable_auxiliar&.estado

        detalle
      end

      def validar_reintento!(partida, factura)
        raise Error, 'La clave de idempotencia existe sin una partida legible.' unless partida
        detalle_gl = detalle_gl_cxc!(factura)
        identidad_esperada = {
          cabecera_factura_id: factura.id,
          cliente_id: factura.cliente_id,
          divisa_id: factura.divisa_id,
          tasa_cambio_id: factura.tasa_cambio_id,
          configuracion_moneda_extranjera_id: factura.configuracion_moneda_extranjera_id,
          configuracion_moneda_extranjera_version: factura.configuracion_moneda_extranjera_version,
          detalle_asiento_contable_id: detalle_gl.id,
          evento: 'factura',
          lado: 'debito',
          fuente_tasa: factura.fuente_tasa_fx,
          divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
          idempotency_key: "factura_cxc_fx:#{factura.id}:factura:1",
          origen_type: 'CabeceraFactura',
          origen_id: factura.id,
          origen_detalle_type: nil,
          origen_detalle_id: nil,
          partida_origen_id: nil,
          revision: 1,
          fecha_operacion: factura.fecha_equivalente.to_date,
          fecha_tasa: factura.tasa_fecha_aplicada.to_date
        }
        coincide_identidad = identidad_esperada.all? do |campo, esperado|
          actual = partida.public_send(campo)
          if %i[fecha_operacion fecha_tasa].include?(campo)
            actual&.to_date == esperado
          else
            actual.to_s == esperado.to_s
          end
        end
        importes_esperados = {
          importe_divisa: factura.total_divisa_decimal,
          tasa_aplicada: factura.tasa_aplicada,
          importe_funcional: factura.total_funcional_decimal
        }
        coincide_importes = importes_esperados.all? do |campo, esperado|
          esperado.present? && BigDecimal(partida.public_send(campo).to_s).round(10, BigDecimal::ROUND_HALF_UP) ==
            BigDecimal(esperado.to_s).round(10, BigDecimal::ROUND_HALF_UP)
        end
        return partida if coincide_identidad && coincide_importes

        raise Error, 'La clave de idempotencia de la partida CxC FX ya se usó con otro snapshot.'
      end
    end
  end
end
