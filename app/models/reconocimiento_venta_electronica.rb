class ReconocimientoVentaElectronica < ApplicationRecord
  self.table_name = 'reconocimientos_ventas_electronicas'
  belongs_to :cabecera_factura
  belongs_to :configuracion_reconocimiento_electronico
  belongs_to :actor, class_name: 'User'

  ESTADOS = %w[pendiente aplicado rechazado].freeze
  validates :estado, inclusion: { in: ESTADOS }
  validates :fecha_contable, :huella, :snapshot, presence: true
  validate :proteger_identidad, on: :update
  before_destroy do
    errors.add(:base, 'El reconocimiento conserva evidencia histórica.')
    throw :abort
  end

  private

  def proteger_identidad
    return if estado_in_database == 'pendiente' &&
      (changes_to_save.keys - %w[estado resuelto_at ultimo_error updated_at]).empty? &&
      (estado == 'pendiente' || (%w[aplicado rechazado].include?(estado) && resuelto_at.present?))

    errors.add(:base, 'El reconocimiento histórico es inmutable.')
  end
end
