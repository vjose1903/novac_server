class ReversionPagoApertura < ApplicationRecord
  self.table_name = 'reversiones_pago_aperturas'

  belongs_to :pago_factura
  belongs_to :contabilizacion_automatica_original, class_name: 'ContabilizacionAutomatica'
  belongs_to :cabeza_asiento_reverso, class_name: 'CabezaAsientoContable'
  belongs_to :user
  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :pago_factura_id, :cabeza_asiento_reverso_id, :request_key, uniqueness: true
  before_update :proteger
  before_destroy :proteger

  private

  def proteger
    errors.add(:base, 'La reversa de apertura es inmutable.')
    throw(:abort)
  end
end
