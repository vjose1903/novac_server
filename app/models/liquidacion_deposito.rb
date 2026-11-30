class LiquidacionDeposito < ApplicationRecord
  self.table_name = 'liquidaciones_depositos'

  belongs_to :deposito
  belongs_to :configuracion_liquidacion_deposito
  belongs_to :origen_configuracion_liquidacion_deposito
  belongs_to :user
  belongs_to :divisa
  belongs_to :cuenta_bancaria
  belongs_to :cuenta_contable_banco, class_name: 'CuentaContable'
  belongs_to :cuenta_control_banco, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_contrapartida, class_name: 'CuentaContable'
  belongs_to :cuenta_control_contrapartida, class_name: 'CuentaContable'
  belongs_to :contabilizacion_automatica
  belongs_to :cabeza_asiento_contable
  has_one :reversion, class_name: 'ReversionLiquidacionDeposito', dependent: :restrict_with_error

  validates :tipo_origen_snapshot, inclusion: { in: OrigenConfiguracionLiquidacionDeposito::TIPOS }
  validates :modo_contrapartida_snapshot, inclusion: { in: %w[cuenta_fija cuenta_origen_vinculada seleccion_documento] }
  validates :fecha_liquidacion, :request_key, :request_fingerprint, :divisa_codigo_snapshot, :evidencia_bancaria, :plantilla_key, presence: true
  validates :request_key, uniqueness: true
  validates :monto_divisa, :tasa_aplicada, :monto_funcional, numericality: { greater_than: 0 }
  validates :plantilla_version, numericality: { only_integer: true, greater_than: 0 }
  validates :politica_fecha_reversa_snapshot, inclusion: { in: ConfiguracionLiquidacionDeposito::POLITICAS_FECHA_REVERSA }
  validate :cuentas_corresponden_a_snapshot
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  def revertida? = reversion.present?

  private

  def cuentas_corresponden_a_snapshot
    errors.add(:cuenta_control_banco, 'no corresponde al auxiliar bancario guardado.') unless cuenta_contable_banco&.cuenta_control_id == cuenta_control_banco_id
    errors.add(:cuenta_control_contrapartida, 'no corresponde al auxiliar de contrapartida guardado.') unless cuenta_contable_contrapartida&.cuenta_control_id == cuenta_control_contrapartida_id
  end

  def rechazar_mutacion
    errors.add(:base, 'La evidencia de liquidación es append-only y no se puede modificar ni eliminar.')
    throw(:abort)
  end
end
