class ReemplazoFiscalElectronico < ApplicationRecord
  self.table_name = 'reemplazos_fiscales_electronicos'
  belongs_to :factura_origen, class_name: 'CabeceraFactura'
  belongs_to :factura_fiscal, class_name: 'CabeceraFactura'
  belongs_to :configuracion_reemplazo_fiscal
  belongs_to :actor, class_name: 'User'
  validates :clave, :motivo, :huella, :snapshot, presence: true
  validates :estado, inclusion: { in: %w[pendiente aplicado rechazado] }
  validate :proteger_historial, on: :update
  before_destroy do
    errors.add(:base, 'El reemplazo conserva evidencia histórica.')
    throw :abort
  end

  private

  def proteger_historial
    return if estado_in_database == 'pendiente' && (changes_to_save.keys - %w[estado resuelto_at ultimo_error updated_at]).empty? &&
      (estado == 'pendiente' || (%w[aplicado rechazado].include?(estado) && resuelto_at.present?))

    errors.add(:base, 'El reemplazo histórico es inmutable.')
  end
end
