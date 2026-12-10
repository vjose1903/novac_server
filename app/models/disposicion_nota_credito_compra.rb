class DisposicionNotaCreditoCompra < ApplicationRecord
  self.table_name = 'disposiciones_notas_credito_compras'

  belongs_to :nota_credito_compra
  belongs_to :user

  validates :request_key, :request_fingerprint, :fecha_disposicion, :motivo, presence: true
  validates :request_key, uniqueness: true, length: { maximum: 128 }
  validates :request_fingerprint, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :nota_credito_compra_id, uniqueness: true
  validates :motivo, length: { maximum: 2000 }
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def rechazar_mutacion
    errors.add(:base, 'La disposición local de la captura es inmutable.')
    throw(:abort)
  end
end
