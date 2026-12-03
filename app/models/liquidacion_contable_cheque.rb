class LiquidacionContableCheque < ApplicationRecord
  self.table_name = 'liquidaciones_contables_cheques'

  belongs_to :cheque
  belongs_to :pago_factura
  belongs_to :user
  belongs_to :cuenta_bancaria
  belongs_to :cuenta_contable_banco, class_name: 'CuentaContable'
  belongs_to :cuenta_control_banco, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_transito, class_name: 'CuentaContable'
  belongs_to :cuenta_control_transito, class_name: 'CuentaContable'
  belongs_to :contabilizacion_original, class_name: 'ContabilizacionAutomatica'
  belongs_to :asiento_original, class_name: 'CabezaAsientoContable'
  belongs_to :contabilizacion_automatica, class_name: 'ContabilizacionAutomatica'
  belongs_to :cabeza_asiento_contable, class_name: 'CabezaAsientoContable'
  has_one :reversion, class_name: 'ReversionLiquidacionContableCheque', dependent: :restrict_with_error

  validates :fecha_liquidacion, :evidencia_bancaria, :request_key, :request_fingerprint,
    :plantilla_pago_key, :plantilla_liquidacion_key, presence: true
  validates :request_key, uniqueness: true
  validates :monto_funcional, numericality: { greater_than: 0 }
  validates :plantilla_pago_version, numericality: { only_integer: true, greater_than: 0 }
  validates :plantilla_liquidacion_version, numericality: { only_integer: true, greater_than: 0 }
  validate :cuentas_corresponden_a_snapshot
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  def revertida? = reversion.present?

  private

  def cuentas_corresponden_a_snapshot
    errors.add(:cuenta_control_banco, 'no corresponde al auxiliar bancario guardado.') unless cuenta_contable_banco&.cuenta_control_id == cuenta_control_banco_id
    errors.add(:cuenta_control_transito, 'no corresponde al auxiliar de tránsito guardado.') unless cuenta_contable_transito&.cuenta_control_id == cuenta_control_transito_id
  end

  def rechazar_mutacion
    errors.add(:base, 'La liquidación del cheque es append-only y no se puede modificar ni eliminar.')
    throw(:abort)
  end
end
