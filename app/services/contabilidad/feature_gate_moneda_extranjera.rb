module Contabilidad
  module FeatureGateMonedaExtranjera
    VENTAS_FX_HABILITADAS = false
    PARTIDAS_CXC_FX_HABILITADAS = false

    MENSAJE_VENTA_BLOQUEADA = 'Las facturas de venta en moneda extranjera todavía no están habilitadas. Configure el subledger de clientes y los medios de pago en moneda extranjera antes de emitirlas.'.freeze

    module_function

    def mensaje_bloqueo_venta(params:, factura_actual: nil)
      tipo_actual = factura_actual&.tipo
      if tipo_actual.to_s.casecmp('venta').zero? && factura_actual&.divisa_id.present? &&
          !divisa_principal_activa?(factura_actual.divisa_id)
        return MENSAJE_VENTA_BLOQUEADA
      end

      tipo = obtener_parametro(params, :tipo).presence || factura_actual&.tipo
      return nil unless tipo.to_s.casecmp('venta').zero?

      tiene_divisa = params.respond_to?(:key?) && (params.key?(:divisa_id) || params.key?('divisa_id'))
      divisa_solicitada = obtener_parametro(params, :divisa_id) if tiene_divisa
      return nil if divisa_solicitada.blank?
      return nil if divisa_principal_activa?(divisa_solicitada)

      VENTAS_FX_HABILITADAS ? nil : MENSAJE_VENTA_BLOQUEADA
    end

    def asegurar_partida_cxc_fx_habilitada!
      return true if PARTIDAS_CXC_FX_HABILITADAS

      raise Error, 'La escritura del subledger de cuentas por cobrar en moneda extranjera todavía no está habilitada.'
    end

    def obtener_parametro(params, key)
      return nil unless params.respond_to?(:key?)
      return params[key] if params.key?(key)

      params[key.to_s]
    end
    private_class_method :obtener_parametro

    def divisa_principal_activa?(divisa_id)
      divisa = Divisa.find_by(id: divisa_id)
      divisa.present? && divisa.estado && divisa.is_principal
    end
    private_class_method :divisa_principal_activa?

    class Error < StandardError; end
  end
end
