class AperturaEfectivoDivisa < ApplicationRecord
  self.table_name = 'aperturas_efectivo_divisas'

  ESTADOS = %w[borrador aprobada descartada].freeze

  belongs_to :periodo_fiscal
  belongs_to :configuracion_flujo_efectivo
  belongs_to :user_creador, class_name: 'User'
  belongs_to :user_actualizador, class_name: 'User', optional: true
  belongs_to :user_aprobador, class_name: 'User', optional: true
  belongs_to :user_descartador, class_name: 'User', optional: true
  has_many :detalles, class_name: 'AperturaEfectivoDivisaDetalle', dependent: :restrict_with_error,
    inverse_of: :apertura_efectivo_divisa

  validates :estado, inclusion: { in: ESTADOS }
  validates :request_key, presence: true, uniqueness: true
  validates :approval_request_key, uniqueness: true, allow_nil: true
  validates :discard_request_key, uniqueness: true, allow_nil: true
  validate :una_apertura_por_estado
  validate :aprobacion_completa
  validate :descarte_completo
  before_update :bloquear_actualizacion_final
  before_destroy :bloquear_eliminacion_final

  private

  def una_apertura_por_estado
    return unless %w[borrador aprobada].include?(estado)
    return unless self.class.where(estado: estado).where.not(id: id).exists?

    errors.add(:estado, 'ya existe una posición inicial de este estado para la instalación.')
  end

  def aprobacion_completa
    return unless estado == 'aprobada'

    errors.add(:user_aprobador, 'debe identificar a quien aprobó la posición inicial.') if user_aprobador_id.blank?
    errors.add(:aprobada_at, 'debe registrar la fecha de aprobación.') if aprobada_at.blank?
    errors.add(:approval_request_key, 'debe identificar la solicitud de aprobación.') if approval_request_key.blank?
  end

  def descarte_completo
    return unless estado == 'descartada'

    errors.add(:user_descartador, 'debe identificar a quien descartó el borrador.') if user_descartador_id.blank?
    errors.add(:descartada_at, 'debe registrar la fecha del descarte.') if descartada_at.blank?
    errors.add(:discard_request_key, 'debe identificar la solicitud de descarte.') if discard_request_key.blank?
    errors.add(:motivo_descarte, 'debe indicar el motivo del descarte.') if motivo_descarte.blank?
  end

  def bloquear_actualizacion_final
    return if estado_in_database == 'borrador'

    errors.add(:base, 'Una posición de efectivo aprobada o descartada es inmutable.')
    throw(:abort)
  end

  def bloquear_eliminacion_final
    return if estado_in_database == 'borrador'

    errors.add(:base, 'Una posición de efectivo aprobada o descartada no se puede eliminar.')
    throw(:abort)
  end
end
