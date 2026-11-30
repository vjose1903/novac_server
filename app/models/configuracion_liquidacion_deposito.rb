class ConfiguracionLiquidacionDeposito < ApplicationRecord
  self.table_name = 'configuraciones_liquidaciones_depositos'

  POLITICAS_FECHA_REVERSA = %w[periodo_original siguiente_periodo_abierto].freeze

  has_many :origenes, class_name: 'OrigenConfiguracionLiquidacionDeposito',
    foreign_key: :configuracion_liquidacion_deposito_id, inverse_of: :configuracion_liquidacion_deposito,
    dependent: :restrict_with_error
  belongs_to :user_creacion, class_name: 'User'

  validates :version, numericality: { only_integer: true, greater_than: 0 }, uniqueness: true
  validates :vigente_desde, uniqueness: true
  validates :motivo, :vigente_desde, :publicada_at, presence: true
  validates :motivo, length: { maximum: 500 }
  validates :politica_fecha_reversa, inclusion: { in: POLITICAS_FECHA_REVERSA }
  validate :origenes_completos
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def origenes_completos
    return if publicada_at.blank?
    tipos = OrigenConfiguracionLiquidacionDeposito::TIPOS
    configurados = origenes.to_a
    errors.add(:origenes, 'debe incluir una fila única para cada tipo de origen.') unless configurados.map(&:tipo_origen).sort == tipos.sort
    configurados.each do |origen|
      origen.valid?
      errors.add(:origenes, origen.errors.full_messages.to_sentence) if origen.errors.any?
    end
  end

  def rechazar_mutacion
    return if publicada_at_in_database.blank? && publicada_at.present?
    errors.add(:base, 'La configuración publicada es inmutable; publique una nueva versión posterior.')
    throw(:abort)
  end
end
