class AjusteInventario < ApplicationRecord
  self.table_name = 'ajustes_inventario'
  belongs_to :articulo
  belongs_to :user_creador, class_name: 'User'
  belongs_to :user_aprobador, class_name: 'User', optional: true
  has_one :reversion, class_name: 'ReversionAjusteInventario', dependent: :restrict_with_error

  validates :clase_ajuste, inclusion: { in: %w[conteo merma] }
  validates :estado, inclusion: { in: %w[borrador aprobada] }
  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :request_key, uniqueness: true
  validates :approval_request_key, uniqueness: true, allow_nil: true
  validates :cantidad_indicada, :cantidad_snapshot, :valor_snapshot, numericality: { greater_than_or_equal_to: 0 }
  validates :costo_entrada, numericality: { greater_than: 0 }, allow_nil: true
  validate :aprobacion_completa
  before_update :proteger_aprobado
  before_destroy :proteger_aprobado

  def diferencia
    clase_ajuste == 'merma' ? -cantidad_indicada.to_d : cantidad_indicada.to_d - cantidad_snapshot.to_d
  end

  private

  def aprobacion_completa
    return unless estado == 'aprobada'
    errors.add(:base, 'La aprobación requiere usuario, fecha y clave.') unless user_aprobador_id && aprobada_at && approval_request_key.present?
  end

  def proteger_aprobado
    return unless estado_in_database == 'aprobada'
    errors.add(:base, 'El ajuste aprobado es inmutable; registre una reversa.')
    throw(:abort)
  end
end
