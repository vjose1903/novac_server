require 'bigdecimal'

module Contabilidad
  module MonedaExtranjera
    class ImportesFacturaVenta
      class Error < StandardError; end
      ESCALA_FUNCIONAL = 6
      ESCALA_DOCUMENTO = 2

      def capturar!(factura:)
        return unless venta_fx?(factura)

        tasa = decimal_positivo!(factura.tasa_aplicada, 'tasa aplicada')
        unless factura.tasa_fecha_aplicada&.to_date == factura.fecha_equivalente&.to_date &&
            factura.divisa_codigo_snapshot.present? && factura.fuente_tasa_fx.present? &&
            factura.configuracion_moneda_extranjera_id.present? && factura.configuracion_moneda_extranjera_version.present? &&
            factura.divisa_funcional_id.present? && factura.divisa_funcional_codigo_snapshot.present?
          raise Error, 'La factura extranjera no conserva todos los datos de divisa, tasa, vigencia y moneda funcional.'
        end

        detalles = factura.detalle_facturas.order(:id).to_a.select { |detalle| detalle_contabilizable?(detalle) }
        raise Error, 'La factura extranjera debe tener al menos un detalle contabilizable.' if detalles.empty?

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

      def importes_por_detalle(factura)
        raise Error, 'La factura no tiene snapshots funcionales completos por detalle.' unless venta_fx?(factura)

        factura.detalle_facturas.order(:id).each_with_object({}) do |detalle, resultado|
          next unless detalle_contabilizable?(detalle)
          unless detalle.total_divisa_decimal.present? && detalle.total_funcional_decimal.present? &&
              detalle.itbis_divisa_decimal.present? && detalle.descuento_divisa_decimal.present?
            raise Error, "El detalle #{detalle.id} no conserva el snapshot decimal de factura FX."
          end
          resultado[detalle.id.to_s] = {
            total: decimal_funcional!(detalle.total_funcional_decimal, 'total funcional de línea'),
            itbis: decimal_funcional!(detalle.itbis_funcional_decimal, 'ITBIS funcional de línea'),
            descuento_valor: decimal_funcional!(detalle.descuento_funcional_decimal, 'descuento funcional de línea'),
            fx_original: {
              total: detalle.total_divisa_decimal,
              itbis: detalle.itbis_divisa_decimal,
              descuento_valor: detalle.descuento_divisa_decimal
            }
          }
        end
      end

      def evidencia_para_linea(linea:, factura:, detalle: nil)
        return nil unless venta_fx?(factura)

        key = linea.importe_key.to_s
        valores = if detalle
          {
            total: detalle.total_divisa_decimal,
            itbis: detalle.itbis_divisa_decimal,
            descuento_valor: detalle.descuento_divisa_decimal
          }
        else
          {
            total: factura.total_divisa_decimal,
            itbis: factura.itbis_divisa_decimal,
            descuento_valor: factura.descuento_divisa_decimal
          }
        end
        valores_funcionales = if detalle
          {
            total: detalle.total_funcional_decimal,
            itbis: detalle.itbis_funcional_decimal,
            descuento_valor: detalle.descuento_funcional_decimal
          }
        else
          {
            total: factura.total_funcional_decimal,
            itbis: factura.itbis_funcional_decimal,
            descuento_valor: factura.descuento_funcional_decimal
          }
        end

        importe_divisa = importe_por_clave!(key, valores)
        importe_funcional = importe_por_clave!(key, valores_funcionales)
        tasa = decimal_positivo!(factura.tasa_aplicada, 'tasa aplicada')
        equivalente = convertir(importe_divisa, tasa)
        ajuste = (importe_funcional - equivalente).round(ESCALA_FUNCIONAL, BigDecimal::ROUND_HALF_UP)
        limite_ajuste = detalle ? BigDecimal('0.000003') : [factura.detalle_facturas.count, 3].max * BigDecimal('0.000001')
        unless ajuste.abs <= limite_ajuste
          raise Error, 'El redondeo de una línea excede el límite explícito de conversión FX.'
        end

        {
          divisa_id: factura.divisa_id,
          es_moneda_funcional_snapshot: false,
          tasa_cambio_id: factura.tasa_cambio_id,
          divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
          importe_divisa: importe_divisa,
          tasa_aplicada: tasa,
          fecha_tasa: factura.tasa_fecha_aplicada,
          fuente_tasa: 'tasa_documento',
          ajuste_redondeo_funcional: ajuste
        }
      end

      def importes_documento(factura)
        raise Error, 'La factura no conserva importes FX funcionales completos.' unless venta_fx?(factura)

        {
          total: decimal_funcional!(factura.total_funcional_decimal, 'total funcional'),
          itbis: decimal_funcional!(factura.itbis_funcional_decimal, 'ITBIS funcional'),
          descuento_valor: decimal_funcional!(factura.descuento_funcional_decimal, 'descuento funcional')
        }
      end

      def venta_fx?(factura)
        factura&.tipo.to_s.casecmp('venta').zero? && factura.divisa_id.present? &&
          (venta_fx_historica?(factura) || (factura.divisa&.estado && !factura.divisa.is_principal))
      end

      # Classifies from immutable document evidence, not the mutable active/principal
      # flags on Divisa. This keeps already-posted FX invoices readable after a
      # currency is disabled or later becomes the functional currency.
      def venta_fx_historica?(factura)
        return false unless factura&.tipo.to_s.casecmp('venta').zero? && factura.divisa_id.present?

        tasa = BigDecimal(factura.tasa_aplicada.to_s) if factura.tasa_aplicada.present?
        evidencia_fx = factura.configuracion_moneda_extranjera_id.present? ||
          factura.configuracion_moneda_extranjera_version.present? || factura.fuente_tasa_fx.present? ||
          factura.divisa_funcional_id.present? || factura.divisa_funcional_codigo_snapshot.present? ||
          (tasa.present? && tasa != BigDecimal('1')) ||
          (factura.divisa_codigo_snapshot.present? && factura.divisa_funcional_codigo_snapshot.present? &&
            factura.divisa_codigo_snapshot.to_s.casecmp(factura.divisa_funcional_codigo_snapshot.to_s) != 0)
        evidencia_fx
      rescue ArgumentError, TypeError, FloatDomainError
        # A malformed marked snapshot is still classified as FX so callers fail
        # closed while validating it instead of silently treating it as domestic.
        factura.configuracion_moneda_extranjera_id.present? || factura.fuente_tasa_fx.present? ||
          factura.divisa_funcional_id.present? || factura.divisa_funcional_codigo_snapshot.present?
      end

      def venta_fx_snapshot_completo?(factura)
        return false unless venta_fx_historica?(factura)

        factura.divisa_codigo_snapshot.present? && factura.fuente_tasa_fx.present? &&
          factura.configuracion_moneda_extranjera_id.present? && factura.configuracion_moneda_extranjera_version.present? &&
          factura.divisa_funcional_id.present? && factura.divisa_funcional_codigo_snapshot.present? &&
          factura.tasa_fecha_aplicada&.to_date == factura.fecha_equivalente&.to_date &&
          decimal_positivo!(factura.tasa_aplicada, 'tasa aplicada').positive?
      rescue Error, NoMethodError, ArgumentError, TypeError
        false
      end

      def decimal_funcional!(value, label)
        decimal = BigDecimal(value.to_s)
        raise Error, "El #{label} no está disponible o no es finito." unless decimal.finite? && decimal >= 0

        decimal.round(ESCALA_FUNCIONAL, BigDecimal::ROUND_HALF_UP)
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, "El #{label} no es válido."
      end

      private

      def detalle_contabilizable?(detalle)
        !(detalle.is_devuelto == true && detalle.is_defectuoso != true)
      end

      def validar_sumas_detalle!(filas, cabecera)
        %i[total itbis descuento].each do |rol|
          suma = filas.sum { |fila| fila.first.fetch(rol) }.round(ESCALA_DOCUMENTO, BigDecimal::ROUND_HALF_UP)
          unless suma == cabecera.fetch(rol)
            raise Error, "La suma decimal de #{rol} en los detalles no coincide exactamente con la cabecera extranjera."
          end
        end
      end

      def documento_decimal!(value, label)
        decimal = BigDecimal(value.to_s)
        unless decimal.finite? && decimal >= 0 && (decimal - decimal.round(ESCALA_DOCUMENTO, BigDecimal::ROUND_HALF_UP)).abs <= BigDecimal('0.000001')
          raise Error, "El #{label} debe ser finito, no negativo y estar expresado en centavos."
        end

        decimal.round(ESCALA_DOCUMENTO, BigDecimal::ROUND_HALF_UP)
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, "El #{label} no es válido."
      end

      def decimal_positivo!(value, label)
        decimal = BigDecimal(value.to_s)
        raise Error, "El #{label} debe ser finito y mayor que cero." unless decimal.finite? && decimal.positive?

        decimal
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, "El #{label} no es válido."
      end

      def convertir(importe, tasa)
        resultado = (importe * tasa).round(ESCALA_FUNCIONAL, BigDecimal::ROUND_HALF_UP)
        raise Error, 'El importe convertido a moneda funcional debe ser mayor que cero.' if importe.positive? && !resultado.positive?

        resultado
      end

      def importe_por_clave!(key, valores)
        total = decimal_funcional!(valores[:total], 'total para evidencia')
        itbis = decimal_funcional!(valores[:itbis], 'ITBIS para evidencia')
        descuento = decimal_funcional!(valores[:descuento_valor], 'descuento para evidencia')
        case key
        when 'total' then total
        when 'itbis' then itbis
        when 'descuento_valor' then descuento
        when 'base_neta' then total - itbis
        when 'base_bruta' then total - itbis + descuento
        else
          raise Error, "La fuente #{key} no puede llevar evidencia de factura FX."
        end
      end
    end
  end
end
