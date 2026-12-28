module Inventario
  # The entire lifecycle is released together after isolated QA. The company's
  # costing configuration must still explicitly select the policy.
  class PoliticaFaltantes
    HABILITADA = ENV.fetch('NOVAC_FALTANTES_COSTO_CERO_HABILITADOS', 'false') == 'true'

    def self.captura_permitida?(factura)
      return false unless HABILITADA && system_has_contabilidad == true
      return false unless factura.is_a?(CabeceraFactura) && factura.persisted?

      config = ConfiguracionInventarioCosteo.find_by(singleton_key: 'principal')
      (config&.inventario_negativo == 'permitir_costo_provisional_cero' ||
        (config&.inventario_negativo == 'permitir_con_ultimo_costo' && UltimoCosto.habilitado? &&
          config.tratamiento_faltantes_cierre == 'bloquear_cierre_con_faltantes')) && config.configurada? &&
        factura.tipo.to_s.casecmp('venta').zero? && !factura.is_adelantada? && !factura.is_nota? &&
        factura.pre_factura.blank? && factura.is_external != true && factura.serie != SerieFactura.electronica &&
        factura.tipo_factura&.serie != SerieFactura.electronica && factura.condicion.to_s.casecmp('Crédito').zero? &&
        factura.metodos_de_pago.empty? && factura.detalle_recibos.empty? && factura.pago_factura_detalles.empty?
    end
  end
end
