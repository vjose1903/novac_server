module Contabilidad
  module MonedaExtranjera
    class TasaFacturaVenta
      class Error < StandardError; end

      def resolver!(divisa:, fecha:, tasa_manual: nil)
        raise Error, 'La divisa seleccionada no existe o está inactiva.' unless divisa&.estado

        fecha = fecha.to_date
        if divisa.is_principal
          return {
            divisa_id: divisa.id,
            tasa_cambio_id: nil,
            tasa_aplicada: BigDecimal('1'),
            tasa_fecha_aplicada: fecha,
            divisa_codigo_snapshot: codigo_divisa(divisa),
            divisa_funcional_id: divisa.id,
            divisa_funcional_codigo_snapshot: codigo_divisa(divisa),
            fuente_tasa_fx: 'moneda_funcional',
            configuracion_moneda_extranjera_id: nil,
            configuracion_moneda_extranjera_version: nil
          }
        end

        configuracion, politica = politica_vigente!(fecha)
        tasa, tasa_cambio_id = case politica.fuente_tasa
        when 'tasa_cambio_por_fecha'
          tasa_por_fecha!(divisa, fecha)
        when 'captura_manual'
          [normalizar_tasa!(tasa_manual, 'La tasa manual'), nil]
        else
          raise Error, 'La fuente de tasa configurada para factura_venta no está soportada.'
        end

        moneda_funcional = Divisa.where(estado: true, is_principal: true).limit(2).to_a
        raise Error, 'Debe existir exactamente una divisa funcional activa para convertir la factura.' unless moneda_funcional.one?

        {
          divisa_id: divisa.id,
          tasa_cambio_id: tasa_cambio_id,
          tasa_aplicada: tasa,
          tasa_fecha_aplicada: fecha,
          divisa_codigo_snapshot: codigo_divisa(divisa),
          divisa_funcional_id: moneda_funcional.first.id,
          divisa_funcional_codigo_snapshot: codigo_divisa(moneda_funcional.first),
          fuente_tasa_fx: politica.fuente_tasa,
          configuracion_moneda_extranjera_id: configuracion.id,
          configuracion_moneda_extranjera_version: configuracion.version
        }
      rescue NoMethodError, TypeError, ArgumentError
        raise Error, 'La fecha o la tasa de la factura no son válidas.'
      end

      def validar_snapshot!(factura:)
        raise Error, 'La factura no conserva una tasa FX válida.' unless factura.tasa_aplicada.present?
        normalizar_tasa!(factura.tasa_aplicada, 'La tasa de la factura')
        fecha = factura.fecha_equivalente&.to_date
        raise Error, 'La fecha de la factura no es válida.' unless fecha && factura.tasa_fecha_aplicada&.to_date == fecha
        raise Error, 'La factura no conserva su código de divisa.' if factura.divisa_codigo_snapshot.blank?

        configuracion = ::ConfiguracionMonedaExtranjera.find_by(
          id: factura.configuracion_moneda_extranjera_id,
          version: factura.configuracion_moneda_extranjera_version
        )
        unless configuracion&.publicada_at.present? && configuracion.vigente_desde <= fecha
          raise Error, 'La factura no conserva una versión FX publicada y vigente.'
        end
        politica = configuracion.politicas_monedas_extranjeras.find_by(evento_key: 'factura_venta')
        unless politica&.fuente_tasa == factura.fuente_tasa_fx
          raise Error, 'La fuente de tasa snapshot no coincide con su versión de política.'
        end
        if factura.fuente_tasa_fx == 'tasa_cambio_por_fecha' && factura.tasa_cambio_id.blank?
          raise Error, 'La factura no conserva la identidad de la tasa aplicada.'
        elsif factura.fuente_tasa_fx == 'captura_manual' && factura.tasa_cambio_id.present?
          raise Error, 'La tasa manual no debe apuntar a una tasa mutable del catálogo.'
        end

        true
      end

      private

      def politica_vigente!(fecha)
        configuracion = ::ConfiguracionMonedaExtranjera.includes(:politicas_monedas_extranjeras)
          .where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha)
          .order(vigente_desde: :desc, version: :desc).first
        politica = configuracion&.politicas_monedas_extranjeras&.find { |item| item.evento_key == 'factura_venta' }
        raise Error, 'No existe una política FX de factura de venta publicada y vigente para la fecha del documento.' unless politica

        [configuracion, politica]
      end

      def tasa_por_fecha!(divisa, fecha)
        tasas = TasaCambio.where(divisa_id: divisa.id, fecha_equivalente: fecha).limit(2).to_a
        raise Error, 'No existe una tasa de cambio registrada para la divisa y fecha de la factura.' if tasas.empty?
        raise Error, 'Hay más de una tasa registrada para la divisa y fecha de la factura.' unless tasas.one?

        [normalizar_tasa!(tasas.first.valor, 'La tasa de cambio'), tasas.first.id]
      end

      def normalizar_tasa!(valor, etiqueta)
        tasa = BigDecimal(valor.to_s)
        unless tasa.finite? && tasa.positive? && tasa.round(10, BigDecimal::ROUND_HALF_UP) == tasa
          raise Error, "#{etiqueta} debe ser finita, mayor que cero y tener como máximo 10 decimales."
        end
        tasa
      rescue ArgumentError, TypeError, FloatDomainError
        raise Error, "#{etiqueta} no es válida."
      end

      def codigo_divisa(divisa)
        divisa.code.presence || divisa.simbolo.presence || divisa.nombre
      end
    end
  end
end
