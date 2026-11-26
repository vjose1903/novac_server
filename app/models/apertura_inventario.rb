class AperturaInventario < ApplicationRecord
  ESTADOS = %w[borrador aprobada].freeze

  belongs_to :user_creador, class_name: 'User'
  belongs_to :user_actualizador, class_name: 'User', optional: true
  belongs_to :user_aprobador, class_name: 'User', optional: true
  has_many :detalles, class_name: 'AperturaInventarioDetalle', dependent: :destroy, inverse_of: :apertura_inventario

  validates :estado, inclusion: { in: ESTADOS }
  validates :fecha_corte, :request_key, presence: true
  validates :request_key, uniqueness: true
  validates :approval_request_key, uniqueness: true, allow_nil: true
  validate :aprobacion_completa
  before_update :bloquear_actualizacion_aprobada
  before_destroy :bloquear_eliminacion_aprobada

  private

  def aprobacion_completa
    return unless estado == 'aprobada'

    errors.add(:user_aprobador, 'debe identificar a quien aprobó la apertura.') if user_aprobador_id.blank?
    errors.add(:aprobada_at, 'debe registrar la fecha de aprobación.') if aprobada_at.blank?
    errors.add(:approval_request_key, 'debe identificar la solicitud de aprobación.') if approval_request_key.blank?
  end

  def bloquear_eliminacion_aprobada
    estado_persistido = persisted? ? estado_in_database : estado
    return unless estado_persistido == 'aprobada'

    errors.add(:base, 'Una apertura aprobada es inmutable y no se puede eliminar.')
    throw(:abort)
  end

  def bloquear_actualizacion_aprobada
    return unless estado_in_database == 'aprobada'

    errors.add(:base, 'Una apertura aprobada es inmutable.')
    throw(:abort)
  end
end
