class ReversionConciliacionBancaria < ApplicationRecord
  self.table_name = 'reversiones_conciliaciones_bancarias'

  belongs_to :conciliacion_bancaria
  belongs_to :user
  belongs_to :contabilizacion_automatica
  belongs_to :cabeza_asiento_contable

  validates :request_key, :request_fingerprint, :fecha_efectiva, :motivo, :plantilla_key, :plantilla_version, presence: true
  validates :request_key, uniqueness: true
  validates :motivo, length: { maximum: 500 }
  validates :plantilla_version, numericality: { only_integer: true, greater_than: 0 }
  before_update :impedir_mutacion
  before_destroy :impedir_mutacion

  private

  def impedir_mutacion
    errors.add(:base, 'La reversa FX es histórica e inmutable.')
    throw(:abort)
  end
end
