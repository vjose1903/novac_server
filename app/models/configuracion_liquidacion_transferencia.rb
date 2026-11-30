class ConfiguracionLiquidacionTransferencia < ApplicationRecord
  self.table_name = 'configuraciones_liquidaciones_transferencias'

  POLITICAS_FECHA_REVERSA = %w[periodo_original siguiente_periodo_abierto].freeze

  belongs_to :cuenta_contable_transito, class_name: 'CuentaContable'
  belongs_to :user_creacion, class_name: 'User'

  validates :version, numericality: { only_integer: true, greater_than: 0 }, uniqueness: true
  validates :vigente_desde, uniqueness: true
  validates :vigente_desde, :motivo, :publicada_at, presence: true
  validates :motivo, length: { maximum: 500 }
  validates :politica_fecha_reversa, inclusion: { in: POLITICAS_FECHA_REVERSA }
  validate :cuenta_transito_elegible

  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def cuenta_transito_elegible
    cuenta = cuenta_contable_transito
    return unless cuenta
    control = cuenta.cuenta_control
    elegible = cuenta.estado? && cuenta.is_control == false && cuenta.tipo == 'R' &&
      cuenta.origen == 'D' && cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 1 &&
      control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
    errors.add(:cuenta_contable_transito, 'debe ser una cuenta auxiliar activa de activo, origen débito, con control activo del grupo 1.') unless elegible
  end

  def rechazar_mutacion
    errors.add(:base, 'La configuración publicada es histórica e inmutable; publique una nueva versión con fecha posterior.')
    throw(:abort)
  end
end
