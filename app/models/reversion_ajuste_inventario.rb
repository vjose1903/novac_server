class ReversionAjusteInventario < ApplicationRecord
  self.table_name = 'reversiones_ajustes_inventario'
  belongs_to :ajuste_inventario
  belongs_to :user

  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :request_key, :ajuste_inventario_id, uniqueness: true
  before_update :proteger
  before_destroy :proteger

  private

  def proteger
    errors.add(:base, 'La reversa del ajuste es inmutable.')
    throw(:abort)
  end
end
