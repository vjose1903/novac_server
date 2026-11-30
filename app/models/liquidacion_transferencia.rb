class LiquidacionTransferencia < ApplicationRecord
  self.table_name = 'liquidaciones_transferencias'

  PIERNAS = %w[salida entrada].freeze

  belongs_to :transferencia
  belongs_to :user
  belongs_to :divisa
  belongs_to :cuenta_bancaria
  belongs_to :cuenta_contable_banco, class_name: 'CuentaContable'
  belongs_to :cuenta_control_banco, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_transito, class_name: 'CuentaContable'
  belongs_to :cuenta_control_transito, class_name: 'CuentaContable'
  belongs_to :configuracion_liquidacion_transferencia
  belongs_to :contabilizacion_automatica
  belongs_to :cabeza_asiento_contable
  has_one :reversion, class_name: 'ReversionLiquidacionTransferencia', dependent: :restrict_with_error

  validates :pierna, inclusion: { in: PIERNAS }
  validates :request_key, :request_fingerprint, :fecha_liquidacion, :plantilla_key, presence: true
  validates :request_key, uniqueness: true
  validates :monto_divisa, :monto_funcional, numericality: { greater_than: 0 }
  validates :tasa_aplicada, numericality: { greater_than: 0 }
  validates :plantilla_version, numericality: { only_integer: true, greater_than: 0 }
  validates :politica_fecha_reversa_snapshot, inclusion: { in: ConfiguracionLiquidacionTransferencia::POLITICAS_FECHA_REVERSA }
  validate :cuentas_corresponden_a_snapshot

  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  def revertida?
    reversion.present?
  end

  private

  def cuentas_corresponden_a_snapshot
    return unless cuenta_contable_banco_id && cuenta_control_banco_id && cuenta_contable_transito_id && cuenta_control_transito_id
    errors.add(:cuenta_control_banco, 'no corresponde al auxiliar bancario guardado.') unless cuenta_contable_banco&.cuenta_control_id == cuenta_control_banco_id
    errors.add(:cuenta_control_transito, 'no corresponde al auxiliar de tránsito guardado.') unless cuenta_contable_transito&.cuenta_control_id == cuenta_control_transito_id
  end

  def rechazar_mutacion
    errors.add(:base, 'La evidencia de liquidación es append-only y no se puede modificar ni eliminar.')
    throw(:abort)
  end
end
