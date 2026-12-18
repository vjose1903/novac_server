module Contabilidad
  module AsientosAutomaticos
    class ImporteResolver
      FUENTES_DIRECTAS = %w[total itbis descuento_valor valor_funcional valor_funcional_origen_fx wac_devolucion_compra valor_funcional_recibido valor_funcional_cxc_liberado valor_funcional_cxp_liberado valor_funcional_pagado ganancia_perdida_realizada ganancia_revaluacion_fx perdida_revaluacion_fx monto_pago deposito mora wac_producto_terminado wac_ingrediente sobrante_caja faltante_caja monto_efectivo monto_transferencia].freeze
      FUENTES_DOCUMENTO = %w[neto_tarjeta comision_tarjeta bruto_tarjeta monto_anticipo monto_retencion monto_descuento_cobro cargo_no_recuperado_compra].freeze
      FUENTES_DERIVADAS = %w[base_neta base_bruta].freeze
      FUENTES_VALIDAS = LineaPlantillaAsientoAutomatico::FUENTES_IMPORTE_VALIDAS

      def resolver(key:, importes:, orden:, detalle: nil, valores_detalle: nil, omitir_si_cero: false)
        fuente = key.to_s
        unless FUENTES_VALIDAS.include?(fuente)
          raise ReglaIncompletaError, ["La línea #{orden} usa una fuente de importe desconocida: #{fuente}."]
        end

        valores = (FUENTES_DIRECTAS + FUENTES_DOCUMENTO).index_with do |nombre|
          valor = if valores_detalle.respond_to?(:key?) && valores_detalle.key?(nombre.to_sym)
            valores_detalle[nombre.to_sym]
          elsif detalle
            detalle.read_attribute(nombre)
          else
            valor_hash(importes, nombre)
          end
          nil_como_cero = detalle && omitir_si_cero &&
            %w[itbis descuento_valor mora wac_producto_terminado wac_ingrediente diferencia_wac_debito diferencia_wac_credito].include?(nombre)
          valor.nil? && nil_como_cero ? BigDecimal('0') : valor
        end

        bruto = case fuente
        when *FUENTES_DIRECTAS, *FUENTES_DOCUMENTO
          valores[fuente]
        when 'base_neta'
          calcular_derivado(valores, %w[total itbis], orden) { |total, itbis| total - itbis }
        when 'base_bruta'
          calcular_derivado(valores, %w[total itbis descuento_valor], orden) do |total, itbis, descuento|
            total - itbis + descuento
          end
        end
        raise ReglaIncompletaError, ["Falta el importe '#{fuente}' requerido por la línea #{orden}."] if bruto.nil?

        importe = BigDecimal(bruto.to_s)
        raise ReglaIncompletaError, ["El importe '#{fuente}' de la línea #{orden} debe ser finito."] unless importe.finite?
        importe
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ["El importe '#{fuente}' de la línea #{orden} no es numérico."]
      end

      private

      def calcular_derivado(valores, fuentes, orden)
        crudos = fuentes.map { |fuente| valores[fuente] }
        if crudos.any?(&:nil?)
          faltante = fuentes[crudos.index(nil)]
          raise ReglaIncompletaError, ["Falta el importe '#{faltante}' necesario para calcular la línea #{orden}."]
        end

        yield(*crudos.map { |valor| BigDecimal(valor.to_s) })
      end

      def valor_hash(hash, key)
        return nil unless hash.respond_to?(:key?)
        return hash[key.to_sym] if hash.key?(key.to_sym)
        return hash[key] if hash.key?(key)

        nil
      end
    end
  end
end
