class AperturaContable < ApplicationRecord
  self.table_name = 'aperturas_contables'

  belongs_to :periodo_fiscal
  belongs_to :user_creador, class_name: 'User'
  belongs_to :user_aprobador, class_name: 'User', optional: true
  belongs_to :user_descartador, class_name: 'User', optional: true
  has_many :lineas, class_name: 'AperturaContableLinea', dependent: :restrict_with_error
  has_many :documentos_auxiliares, through: :lineas, source: :apertura_auxiliar_documentos

  validates :estado, inclusion: { in: %w[borrador aprobada descartada] }
  validates :request_key, :request_fingerprint, :snapshot_fingerprint, presence: true
  validates :request_key, :approval_request_key, :discard_request_key, uniqueness: true, allow_nil: true
  validate :estado_inicial_borrador, on: :create
  validate :transicion_completa
  before_update :proteger_historial
  before_destroy :bloquear_borrado

  private

  def estado_inicial_borrador
    errors.add(:estado, 'debe iniciar como borrador.') unless estado == 'borrador'
  end

  def transicion_completa
    if estado == 'aprobada' && [user_aprobador_id, aprobada_at, approval_request_key].any?(&:blank?)
      errors.add(:base, 'La aprobación requiere usuario, fecha y clave.')
    elsif estado == 'descartada' && [user_descartador_id, descartada_at, discard_request_key, motivo_descarte].any?(&:blank?)
      errors.add(:base, 'El descarte requiere usuario, fecha, clave y motivo.')
    end
  end

  def proteger_historial
    campos = changes_to_save.keys - %w[estado user_aprobador_id aprobada_at approval_request_key user_descartador_id descartada_at discard_request_key motivo_descarte updated_at]
    return if estado_in_database == 'borrador' && %w[aprobada descartada].include?(estado) && campos.empty?

    errors.add(:base, 'La apertura conserva evidencia histórica y no se puede modificar o eliminar.')
    throw(:abort)
  end

  def bloquear_borrado
    errors.add(:base, 'La apertura conserva evidencia histórica y no se puede eliminar.')
    throw(:abort)
  end
end
