class ReversionFacturaRecepcionCompra < ApplicationRecord
  self.table_name = 'reversiones_facturas_recepciones_compras'

  belongs_to :cabecera_factura
  belongs_to :user
  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :request_key, :cabecera_factura_id, uniqueness: true
  before_update :inmutable
  before_destroy :inmutable

  private

  def inmutable
    errors.add(:base, 'La reversa de factura desde recepción es histórica.')
    throw(:abort)
  end
end
