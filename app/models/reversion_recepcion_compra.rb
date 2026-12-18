class ReversionRecepcionCompra < ApplicationRecord
  self.table_name = 'reversiones_recepciones_compras'

  belongs_to :recepcion_compra
  belongs_to :user
  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :request_key, :recepcion_compra_id, uniqueness: true
  before_update :inmutable
  before_destroy :inmutable

  private

  def inmutable
    errors.add(:base, 'La reversa de recepción es histórica.')
    throw(:abort)
  end
end
