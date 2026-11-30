class ReversionReciboIngreso < ApplicationRecord
  self.table_name = 'reversiones_recibos_ingresos'

  belongs_to :recibos_ingreso
  belongs_to :contabilizacion_automatica_original, class_name: 'ContabilizacionAutomatica'
  belongs_to :cabeza_asiento_original, class_name: 'CabezaAsientoContable'
  belongs_to :cabeza_asiento_reverso, class_name: 'CabezaAsientoContable'
  belongs_to :user

  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :request_key, uniqueness: true
  validates :recibos_ingreso_id, uniqueness: true
  validates :contabilizacion_automatica_original_id, uniqueness: true
  validates :cabeza_asiento_reverso_id, uniqueness: true
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

  def bloquear_mutacion
    errors.add(:base, 'La reversión contable de un recibo es inmutable.')
    throw(:abort)
  end
end
