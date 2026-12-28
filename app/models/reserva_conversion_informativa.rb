class ReservaConversionInformativa < ApplicationRecord
  self.table_name = 'reservas_conversiones_informativas'
  belongs_to :origen, class_name: 'CabeceraFactura'
  belongs_to :destino, class_name: 'CabeceraFactura'
  belongs_to :configuracion_conversion_informativa
  belongs_to :reconocimiento_venta_electronica
  validates :estado, inclusion: { in: %w[pendiente aplicada rechazada] }
  validates :snapshot, :huella, presence: true
  validate :proteger_identidad, on: :update
  before_destroy { throw :abort }

  private

  def proteger_identidad
    return if estado_in_database == 'pendiente' && %w[aplicada rechazada].include?(estado) &&
      resuelto_at.present? && (changes_to_save.keys - %w[estado resuelto_at updated_at]).empty?
    errors.add(:base, 'La reserva de conversión conserva el historial.')
  end
end
