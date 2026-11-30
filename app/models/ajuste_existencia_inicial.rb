class AjusteExistenciaInicial < ApplicationRecord
  self.table_name = 'ajustes_existencia_iniciales'

  ESTADOS = %w[borrador aprobada].freeze

  belongs_to :articulo
  belongs_to :user_creador, class_name: 'User'
  belongs_to :user_actualizador, class_name: 'User', optional: true
  belongs_to :user_aprobador, class_name: 'User', optional: true
  has_one :reversion, class_name: 'ReversionAjusteExistenciaInicial', dependent: :restrict_with_error

  validates :fecha_efectiva, :cantidad_base, :costo_unitario_funcional, :valor_funcional,
    :existencia_snapshot, :articulo_updated_at_snapshot, :motivo, :estado, :request_key, :request_fingerprint, presence: true
  validates :estado, inclusion: { in: ESTADOS }
  validates :request_key, uniqueness: true
  validates :approval_request_key, uniqueness: true, allow_nil: true
  validates :cantidad_base, numericality: { greater_than: 0 }
  validates :costo_unitario_funcional, numericality: { greater_than: 0 }
  validates :valor_funcional, numericality: { greater_than: 0 }
  validate :aprobacion_completa
  validate :valor_funcional_coherente
  before_update :bloquear_actualizacion_aprobada
  before_destroy :bloquear_eliminacion_aprobada

  private

  def valor_funcional_coherente
    return if cantidad_base.blank? || costo_unitario_funcional.blank? || valor_funcional.blank?

    esperado = (cantidad_base.to_d * costo_unitario_funcional.to_d).round(8, BigDecimal::ROUND_HALF_UP)
    errors.add(:valor_funcional, 'no coincide con la cantidad por el costo unitario redondeado a ocho decimales.') unless esperado == valor_funcional.to_d
  end

  def aprobacion_completa
    return unless estado == 'aprobada'

    errors.add(:user_aprobador, 'debe identificar a quien aprobó el ajuste.') if user_aprobador_id.blank?
    errors.add(:aprobada_at, 'debe registrar la fecha de aprobación.') if aprobada_at.blank?
    errors.add(:approval_request_key, 'debe identificar la solicitud de aprobación.') if approval_request_key.blank?
  end

  def bloquear_actualizacion_aprobada
    return unless estado_in_database == 'aprobada'

    errors.add(:base, 'Un ajuste aprobado es inmutable; corríjalo mediante su flujo de reversa compensatoria.')
    throw(:abort)
  end

  def bloquear_eliminacion_aprobada
    estado_guardado = persisted? ? estado_in_database : estado
    return unless estado_guardado == 'aprobada'

    errors.add(:base, 'Un ajuste aprobado no se puede eliminar; corríjalo con un reverso compensatorio.')
    throw(:abort)
  end
end
