class ReservaNotaCreditoElectronicaLocal < ApplicationRecord
  self.table_name = 'reservas_notas_credito_electronicas_locales'

  belongs_to :nota
  belongs_to :cabecera_factura
  belongs_to :configuracion_reconocimiento_nota_credito
  belongs_to :actor, class_name: 'User'
  validates :fecha_contable, :huella, :snapshot, presence: true
  validates :estado, inclusion: { in: %w[pendiente aplicado rechazado] }
  validate :proteger_identidad, on: :update
  before_destroy do
    errors.add(:base, 'La reserva conserva evidencia histórica.')
    throw :abort
  end

  private

  def proteger_identidad
    return if estado_in_database == 'pendiente' &&
      (changes_to_save.keys - %w[estado resuelto_at updated_at]).empty? &&
      %w[aplicado rechazado].include?(estado) && resuelto_at.present?

    errors.add(:base, 'La reserva histórica es inmutable.')
  end
end
