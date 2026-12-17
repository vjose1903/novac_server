module Contabilidad
  module FeatureGateMonedaExtranjera
    VENTAS_FX_HABILITADAS = false
    PARTIDAS_CXC_FX_HABILITADAS = false
    PARTIDAS_CXC_FACTURAS_FX_HABILITADAS = false
    PARTIDAS_CXC_COBROS_FX_HABILITADAS = false
    RECIBOS_FX_HABILITADOS = false
    PAGOS_SUPLIDOR_FX_HABILITADOS = ENV.fetch('NOVAC_PAGOS_SUPLIDOR_FX_HABILITADOS', 'false') == 'true'

    MENSAJE_VENTA_BLOQUEADA = 'Las facturas de venta en moneda extranjera todavía no están habilitadas. Configure el subledger de clientes y los medios de pago en moneda extranjera antes de emitirlas.'.freeze

    module_function

    def mensaje_bloqueo_venta(params:, factura_actual: nil)
      tipo_actual = factura_actual&.tipo
      if tipo_actual.to_s.casecmp('venta').zero? && factura_actual&.divisa_id.present? &&
          !divisa_principal_activa?(factura_actual.divisa_id) && !VENTAS_FX_HABILITADAS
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

    def asegurar_partida_cxc_fx_habilitada!(evento: nil, partida: nil)
      habilitada = case evento.to_s
      when 'factura'
        PARTIDAS_CXC_FACTURAS_FX_HABILITADAS
      when 'apertura'
        partida&.apertura_auxiliar_documento&.aprobado? == true
      when 'cobro'
        PARTIDAS_CXC_COBROS_FX_HABILITADAS
      when 'reversa'
        reversa_recibo_fx_valida?(partida)
      when 'revaluacion', 'reversa_revaluacion'
        Contabilidad::RevaluacionAuxiliaresFx.habilitada?
      else
        PARTIDAS_CXC_FX_HABILITADAS
      end
      return true if habilitada

      raise Error, "La escritura del subledger de cuentas por cobrar FX para #{evento.presence || 'este evento'} todavía no está habilitada."
    end

    def reversa_recibo_fx_valida?(partida)
      return false unless partida&.evento == 'reversa' && partida.fuente_tasa == 'reversa' && partida.lado == 'debito'

      original = partida.partida_origen
      reversion = partida.origen
      original&.evento == 'cobro' && original.lado == 'credito' && original.fuente_tasa == 'valor_en_libros' &&
        original.origen_type == 'RecibosIngreso' && reversion.is_a?(ReversionReciboIngreso) &&
        original.origen_id.to_s == reversion.recibos_ingreso_id.to_s &&
        partida.cabecera_factura_id.to_s == original.cabecera_factura_id.to_s &&
        partida.detalle_asiento_contable_id.present? &&
        partida.detalle_asiento_contable&.cabeza_asiento_contable_id.to_s == reversion.cabeza_asiento_reverso_id.to_s
    rescue ActiveRecord::RecordNotFound, NoMethodError
      false
    end

    def asegurar_recibo_fx_habilitado!
      return true if RECIBOS_FX_HABILITADOS

      raise Error, 'La contabilización de recibos FX permanece bloqueada hasta completar y revisar su reversa compensatoria.'
    end

    def asegurar_pago_suplidor_fx_habilitado!
      return true if PAGOS_SUPLIDOR_FX_HABILITADOS

      raise Error, 'Los pagos FX a suplidores permanecen bloqueados hasta completar la revisión integral del circuito.'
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
