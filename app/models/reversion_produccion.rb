class ReversionProduccion < ApplicationRecord
  self.table_name = 'reversiones_producciones'
  belongs_to :produccion
  belongs_to :user

  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :request_key, uniqueness: true
  validates :produccion_id, uniqueness: true
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

  def bloquear_mutacion
    errors.add(:base, 'La reversa de producción es inmutable.')
    throw(:abort)
  end
end
