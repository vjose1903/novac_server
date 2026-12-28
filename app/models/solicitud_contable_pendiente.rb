class SolicitudContablePendiente < ApplicationRecord
  self.table_name = 'solicitudes_contables_pendientes'

  belongs_to :usuario, class_name: 'User'
  belongs_to :cabecera_factura, optional: true
  belongs_to :recibos_ingreso, optional: true
  has_many :intentos_reproceso_contable, class_name: 'IntentoReprocesoContable',
           foreign_key: :solicitud_contable_pendiente_id, dependent: :restrict_with_error

  validates :idempotency_key, :fingerprint, :payload_fingerprint, :fecha, :payload, presence: true
  validates :idempotency_key, uniqueness: true
  validates :estado, inclusion: { in: %w[pendiente resuelta] }
  validates :tipo_origen, inclusion: { in: %w[venta recibo] }
  validate :proteger_identidad, on: :update
  before_destroy do
    errors.add(:base, 'La solicitud conserva evidencia contable.')
    throw(:abort)
  end

  private

  def proteger_identidad
    if estado_in_database == 'resuelta' || (changes_to_save.keys - %w[estado ultimo_error cabecera_factura_id recibos_ingreso_id resuelta_at updated_at]).any?
      errors.add(:base, 'La identidad de la solicitud contable es inmutable.')
    end
  end
end
