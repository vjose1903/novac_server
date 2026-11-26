require 'bigdecimal'

module Inventario
  class EventoSalidaFacturaAdelantada
    class Error < StandardError; end

    OPCIONES = ConfiguracionInventarioCosteo::EVENTO_SALIDA_FACTURA_ADELANTADA

    def self.capturar_para_factura!
      evento = ConfiguracionInventarioCosteo.find_by(singleton_key: 'principal')&.evento_salida_factura_adelantada
      unless OPCIONES.include?(evento)
        raise Error, 'Configure cuándo se descuenta el inventario de una factura adelantada antes de registrar la factura.'
      end

      evento
    end

    def self.evento_de(factura)
      validar_evento!(factura&.evento_salida_factura_adelantada)
    end

    def self.validar_evento!(evento)
      raise Error, 'El documento no tiene una política de salida de inventario válida.' unless OPCIONES.include?(evento)

      evento
    end

    def self.descuenta_al_facturar?(factura)
      evento_de(factura) == 'al_facturar'
    end

    def self.descuenta_al_conducir?(factura)
      evento_de(factura) == 'al_conducir'
    end

    def self.retirado_despues_de_despacho!(detalle_factura, cantidad)
      cantidad = BigDecimal(cantidad.to_s)
      facturado = BigDecimal(detalle_factura.cantidad_en_unidades.to_s)
      retirado = BigDecimal((detalle_factura.retirado || 0).to_s)
      raise Error, 'La cantidad del conduce debe ser mayor a cero.' unless cantidad.positive?
      raise Error, 'La cantidad del conduce supera las unidades pendientes de despacho de la factura.' if cantidad > facturado - retirado

      retirado + cantidad
    rescue ArgumentError, TypeError
      raise Error, 'Las unidades facturadas, retiradas y despachadas deben ser cantidades numéricas válidas.'
    end

    def self.retirado_despues_de_anulacion!(detalle_factura, cantidad)
      cantidad = BigDecimal(cantidad.to_s)
      retirado = BigDecimal((detalle_factura.retirado || 0).to_s)
      raise Error, 'La cantidad del conduce debe ser mayor a cero.' unless cantidad.positive?
      raise Error, 'El conduce excede el total registrado como retirado en la factura adelantada.' if cantidad > retirado

      retirado - cantidad
    rescue ArgumentError, TypeError
      raise Error, 'Las unidades retiradas y despachadas deben ser cantidades numéricas válidas.'
    end
  end
end
