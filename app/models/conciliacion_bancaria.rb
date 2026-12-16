class ConciliacionBancaria < ApplicationRecord
  attr_accessor :cancelacion_auditada_en_proceso
  self.table_name = 'conciliaciones_bancarias'
  belongs_to :cuenta_bancaria
  belongs_to :divisa
  belongs_to :cuenta_contable
  belongs_to :periodo_fiscal
  belongs_to :usuario_creador, class_name: 'User'
  belongs_to :usuario_cerrador, class_name: 'User', optional: true
  belongs_to :usuario_cancelador, class_name: 'User', optional: true
  has_many :partidas_extractos_bancarios, class_name: 'PartidaExtractoBancario', dependent: :restrict_with_error
  has_one :reversion_conciliacion_bancaria, dependent: :restrict_with_error
  belongs_to :configuracion_moneda_extranjera, optional: true
  belongs_to :tasa_cambio_apertura, class_name: 'TasaCambio', optional: true
  belongs_to :tasa_cambio_cierre, class_name: 'TasaCambio', optional: true
  belongs_to :asiento_revaluacion_apertura, class_name: 'CabezaAsientoContable', optional: true
  belongs_to :asiento_revaluacion_cierre, class_name: 'CabezaAsientoContable', optional: true
  belongs_to :asiento_reversa_revaluacion, class_name: 'CabezaAsientoContable', optional: true

  ESTADOS = %w[abierta cerrada cancelada].freeze

  validates :estado, inclusion: { in: ESTADOS }
  validates :fecha_desde, :fecha_hasta, :saldo_inicial_extracto, presence: true
  validates :saldo_final_extracto, presence: true
  validate :fechas_ordenadas
  validate :validar_cancelacion
  validate :cancelacion_solo_por_servicio
  before_update :proteger_estado_final
  before_destroy :proteger_estado_final

  scope :cerradas, -> { where(estado: 'cerrada') }
  scope :abiertas, -> { where(estado: 'abierta') }

  private

  def fechas_ordenadas
    return if fecha_desde.blank? || fecha_hasta.blank? || fecha_desde <= fecha_hasta

    errors.add(:fecha_hasta, 'debe ser igual o posterior a la fecha de inicio.')
  end

  def validar_cancelacion
    return unless estado == 'cancelada'
    return if motivo_cancelacion.present? && usuario_cancelador_id.present? && cancelada_at.present?

    errors.add(:base, 'La cancelación requiere motivo, usuario y fecha.')
  end

  def cancelacion_solo_por_servicio
    return unless estado == 'cancelada' && will_save_change_to_estado?
    return if cancelacion_auditada_en_proceso

    errors.add(:estado, 'solo se puede cancelar mediante el flujo auditado.')
  end

  def proteger_estado_final
    return unless %w[cerrada cancelada].include?(estado_in_database)

    errors.add(:base, 'Una conciliación cerrada o cancelada es inmutable.')
    throw(:abort)
  end
end
