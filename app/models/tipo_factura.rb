class TipoFactura < ApplicationRecord
	has_one :secuencia_factura, -> { order(:id) }
	has_one :secuencia_comprobante

end
