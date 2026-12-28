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
  belongs_to :recibo_ingreso, class_name: 'RecibosIngreso', optional: true
  belongs_to :tender_recibo_divisa, optional: true
  belongs_to :cheque_recibido, optional: true
  has_one :reversion, class_name: 'ReversionLiquidacionDeposito', dependent: :restrict_with_error

  validates :tipo_origen_snapshot, inclusion: { in: OrigenConfiguracionLiquidacionDeposito::TIPOS }
  validates :modo_contrapartida_snapshot, inclusion: { in: %w[cuenta_fija cuenta_origen_vinculada seleccion_documento] }
  validates :fecha_liquidacion, :request_key, :request_fingerprint, :divisa_codigo_snapshot, :evidencia_bancaria, :plantilla_key, presence: true
  validates :request_key, uniqueness: true
  validates :tender_recibo_divisa_id, uniqueness: true, allow_nil: true
  validates :monto_divisa, :tasa_aplicada, :monto_funcional, numericality: { greater_than: 0 }
  validates :plantilla_version, numericality: { only_integer: true, greater_than: 0 }
  validates :politica_fecha_reversa_snapshot, inclusion: { in: ConfiguracionLiquidacionDeposito::POLITICAS_FECHA_REVERSA }
  validate :cuentas_corresponden_a_snapshot
  validate :vinculo_recibo_coherente
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  def revertida? = reversion.present?

  private

  def cuentas_corresponden_a_snapshot
    errors.add(:cuenta_control_banco, 'no corresponde al auxiliar bancario guardado.') unless cuenta_contable_banco&.cuenta_control_id == cuenta_control_banco_id
    errors.add(:cuenta_control_contrapartida, 'no corresponde al auxiliar de contrapartida guardado.') unless cuenta_contable_contrapartida&.cuenta_control_id == cuenta_control_contrapartida_id
  end

  def vinculo_recibo_coherente
    vinculado = tipo_origen_snapshot == 'cobro_vinculado'
    if vinculado
      errors.add(:recibo_ingreso, 'es obligatorio para un cobro vinculado.') unless recibo_ingreso_id.present?
      errors.add(:base, 'Seleccione exactamente un tender FX o cheque recibido.') unless tender_recibo_divisa_id.present? ^ cheque_recibido_id.present?
      if tender_recibo_divisa && tender_recibo_divisa.recibos_ingreso_id.to_s != recibo_ingreso_id.to_s
        errors.add(:tender_recibo_divisa, 'debe pertenecer al recibo vinculado guardado.')
      end
      snapshot = (snapshot_monetario || {}).with_indifferent_access
      errors.add(:snapshot_monetario, 'debe conservar la identidad y la cuenta histórica del tender FX.') if tender_recibo_divisa_id.present? &&
        !(
        snapshot[:recibo_ingreso_id].to_s == recibo_ingreso_id.to_s &&
        snapshot[:tender_recibo_divisa_id].to_s == tender_recibo_divisa_id.to_s &&
        snapshot[:cuenta_bancaria_origen_id].present? && snapshot[:cuenta_contable_origen_id].present?)
      if cheque_recibido && cheque_recibido.recibos_ingreso_id != recibo_ingreso_id
        errors.add(:cheque_recibido, 'debe pertenecer al recibo vinculado.')
      end
    elsif recibo_ingreso_id.present? || tender_recibo_divisa_id.present? || cheque_recibido_id.present?
      errors.add(:base, 'El vínculo a recibo solo aplica al origen cobro_vinculado.')
    end
  end

  def rechazar_mutacion
    errors.add(:base, 'La evidencia de liquidación es append-only y no se puede modificar ni eliminar.')
    throw(:abort)
  end
end
