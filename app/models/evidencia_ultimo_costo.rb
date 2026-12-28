class EvidenciaUltimoCosto < ApplicationRecord
  self.table_name = 'evidencias_ultimo_costo'

  TIPOS = %w[provisional regularizacion nota_pendiente reversa].freeze

  belongs_to :politica_ultimo_costo
  belongs_to :faltante_inventario_valorizado
  belongs_to :movimiento_fuente, class_name: 'MovimientoInventarioValorizado'
  belongs_to :asignacion_regularizacion_faltante, optional: true
  belongs_to :asignacion_faltante_nota_credito, optional: true
  belongs_to :reversa_de, class_name: 'EvidenciaUltimoCosto', optional: true
  belongs_to :contabilizacion_automatica, optional: true
  belongs_to :actor, class_name: 'User'

  validates :tipo, inclusion: { in: TIPOS }
  validates :fecha_efectiva, :fuente_snapshot, :request_key, :fingerprint, presence: true
  validates :request_key, uniqueness: true
  validates :cantidad_base, :costo_unitario_snapshot, numericality: { greater_than: 0 }
  validates :provisional_snapshot, :real_snapshot, numericality: { greater_than_or_equal_to: 0 }
  before_update :inmutable
  before_destroy :inmutable

  private

  def inmutable
    errors.add(:base, 'La evidencia es inmutable; registre una compensación.')
    throw(:abort)
  end
end
