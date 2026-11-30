class ReversionAjusteExistenciaInicial < ApplicationRecord
  self.table_name = 'reversiones_ajustes_existencia_iniciales'

  belongs_to :ajuste_existencia_inicial
  belongs_to :user

  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :request_key, uniqueness: true
  validates :ajuste_existencia_inicial_id, uniqueness: true
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

  def bloquear_mutacion
    errors.add(:base, 'La reversa de un ajuste aprobado es inmutable.')
    throw(:abort)
  end
end
