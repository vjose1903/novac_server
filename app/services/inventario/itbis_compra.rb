module Inventario
  # El tratamiento fiscal se elige al registrar la compra y se conserva por línea.
  class ItbisCompra
    TRATAMIENTOS = %w[separar_credito_fiscal incluir_en_costo].freeze
    POR_LINEA = 'por_linea_explicita'.freeze

    class Error < StandardError; end

    def self.resolver_entrada!(politica:, itbis:, seleccion:, requerido:, numero:)
      if itbis.zero?
        raise Error, "La línea #{numero} no tiene ITBIS para clasificar." if seleccion.present?
        return nil
      end
      if politica == POR_LINEA
        return seleccion if TRATAMIENTOS.include?(seleccion)
        raise Error, "Seleccione el tratamiento del ITBIS de la línea #{numero}."
      end
      if TRATAMIENTOS.include?(politica)
        if seleccion.present? && seleccion != politica
          raise Error, "El tratamiento del ITBIS de la línea #{numero} contradice la política de compra."
        end
        return politica
      end
      raise Error, 'Configure el tratamiento del ITBIS de compra antes de contabilizar.' if requerido || seleccion.present?
      nil
    end

    def self.historico!(politica:, detalle:)
      return nil unless detalle.itbis.to_d.positive?

      snapshot = detalle.itbis_tratamiento_snapshot
      if politica == POR_LINEA
        return snapshot if TRATAMIENTOS.include?(snapshot)
      elsif TRATAMIENTOS.include?(politica) && (snapshot.nil? || snapshot == politica)
        # Las compras anteriores al snapshot por línea conservan la política en cabecera.
        return politica
      end
      raise Error, 'La línea de compra no conserva un tratamiento histórico verificable del ITBIS.'
    end
  end
end
