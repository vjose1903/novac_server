module Inventario
  class CapacidadesProduccion
    HABILITADA = ENV.fetch('NOVAC_COSTOS_PRODUCCION_HABILITADOS', 'false') == 'true'

    def self.habilitada?
      HABILITADA && system_has_contabilidad == true
    end
  end
end
