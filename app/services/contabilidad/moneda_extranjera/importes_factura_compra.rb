require 'bigdecimal'

module Contabilidad
  module MonedaExtranjera
    class ImportesFacturaCompra
      class Error < StandardError; end

      ESCALA_FUNCIONAL = 6
      ESCALA_DOCUMENTO = 2

      def capturar!(factura:)
        return unless compra_credito?(factura)

        tasa = decimal_positivo!(factura.tasa_aplicada, 'tasa aplicada')
        unless factura.tasa_fecha_aplicada&.to_date == factura.fecha_equivalente&.to_date && factura.divisa_codigo_snapshot.present? &&
            (!factura.divisa.is_principal || (tasa == 1 && factura.divisa_funcional_id == factura.divisa_id))
          raise Error, 'La compra extranjera no conserva su divisa, fecha de tasa y tasa histórica completas.'
        end

        detalles = factura.detalle_facturas.order(:id).to_a.select { |detalle| detalle_contabilizable?(detalle) }
        raise Error, 'La compra extranjera debe tener al menos un detalle para capturar sus importes FX.' if detalles.empty?

        filas = detalles.map do |detalle|
          original = {
            total: documento_decimal!(detalle.total, 'total de línea'),
            itbis: documento_decimal!(detalle.itbis || 0, 'ITBIS de línea'),
            descuento: documento_decimal!(detalle.descuento_valor || 0, 'descuento de línea')
          }
          funcional = original.transform_values { |importe| convertir(importe, tasa) }
          detalle.assign_attributes(
            total_divisa_decimal: original[:total],
            itbis_divisa_decimal: original[:itbis],
            descuento_divisa_decimal: original[:descuento],
            total_funcional_decimal: funcional[:total],
            itbis_funcional_decimal: funcional[:itbis],
            descuento_funcional_decimal: funcional[:descuento]
          )
          detalle.save!
          [original, funcional]
        end

        originales = {
          total: documento_decimal!(factura.total_factura, 'total de factura'),
          itbis: documento_decimal!(factura.itbis || 0, 'ITBIS de factura'),
          descuento: documento_decimal!(factura.descuento || 0, 'descuento de factura')
        }
        validar_sumas_detalle!(filas, originales)

        funcionales_detalle = filas.map(&:last)
        funcionales_factura = %i[total itbis descuento].index_with do |rol|
          funcionales_detalle.sum { |fila| fila.fetch(rol) }.round(ESCALA_FUNCIONAL, BigDecimal::ROUND_HALF_UP)
        end
        funcionales_directos = originales.transform_values { |importe| convertir(importe, tasa) }
        deltas = funcionales_factura.to_h do |rol, valor|
          [rol, (valor - funcionales_directos.fetch(rol)).round(ESCALA_FUNCIONAL, BigDecimal::ROUND_HALF_UP)]
        end

        factura.update!(
          total_divisa_decimal: originales[:total],
          itbis_divisa_decimal: originales[:itbis],
          descuento_divisa_decimal: originales[:descuento],
          total_funcional_decimal: funcionales_factura[:total],
          itbis_funcional_decimal: funcionales_factura[:itbis],
          descuento_funcional_decimal: funcionales_factura[:descuento],
          total_funcional_redondeo_decimal: deltas[:total],
          itbis_funcional_redondeo_decimal: deltas[:itbis],
          descuento_funcional_redondeo_decimal: deltas[:descuento]
        )
        factura
      rescue ActiveRecord::RecordInvalid => error
        raise Error, error.record.errors.full_messages.join(' ')
      end

      def compra_fx_credito?(factura)
        factura&.tipo.to_s.casecmp('compra').zero? && factura.condicion.to_s.casecmp('crédito').zero? &&
          factura.divisa_id.present? && factura.divisa&.is_principal == false
      end

      def compra_credito?(factura)
        compra_fx_credito?(factura) || (factura&.tipo.to_s.casecmp('compra').zero? &&
          factura.condicion.to_s.casecmp('crédito').zero? && factura.divisa&.is_principal == true)
      end

      private

      def detalle_contabilizable?(detalle)
        !(detalle.is_devuelto == true && detalle.is_defectuoso != true)
      end

      def validar_sumas_detalle!(filas, cabecera)
        %i[total itbis descuento].each do |rol|
          suma = filas.sum { |fila| fila.first.fetch(rol) }.round(ESCALA_DOCUMENTO, BigDecimal::ROUND_HALF_UP)
          unless suma == cabecera.fetch(rol)
            raise Error, "La suma decimal de #{rol} en los detalles no coincide exactamente con la cabecera de compra FX."
          end
        end
      end

      def documento_decimal!(value, label)
        decimal = BigDecimal(value.to_s)
        unless decimal.finite? && decimal >= 0 &&
            (decimal - decimal.round(ESCALA_DOCUMENTO, BigDecimal::ROUND_HALF_UP)).abs <= BigDecimal('0.000001')
          raise Error, "El #{label} de compra FX debe ser finito, no negativo y estar expresado en centavos."
        end

        decimal.round(ESCALA_DOCUMENTO, BigDecimal::ROUND_HALF_UP)
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, "El #{label} de compra FX no es válido."
      end

      def decimal_positivo!(value, label)
        decimal = BigDecimal(value.to_s)
        raise Error, "La #{label} de compra FX debe ser finita y mayor que cero." unless decimal.finite? && decimal.positive?

        decimal
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, "La #{label} de compra FX no es válida."
      end

      def convertir(importe, tasa)
        resultado = (importe * tasa).round(ESCALA_FUNCIONAL, BigDecimal::ROUND_HALF_UP)
        raise Error, 'El importe convertido a moneda funcional debe ser mayor que cero.' if importe.positive? && !resultado.positive?

        resultado
      end
    end
  end
end
