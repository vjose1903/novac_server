class RechazoChequeRecibido < ApplicationRecord
  self.table_name = 'rechazos_cheques_recibidos'
  belongs_to :cheque_recibido
  belongs_to :configuracion_cheques_recibidos, class_name: 'ConfiguracionChequesRecibidos'
  belongs_to :reversion_recibo_ingreso, class_name: 'ReversionReciboIngreso'
  belongs_to :reversion_liquidacion_deposito, class_name: 'ReversionLiquidacionDeposito', optional: true
  belongs_to :user
  validates :fecha_efectiva, :motivo, :evidencia_bancaria, :request_key, :request_fingerprint, presence: true
  validates :tratamiento_snapshot, inclusion: { in: ['revertir_cobro'] }
  before_update :inmutable
  before_destroy :inmutable

  private

  def inmutable
    errors.add(:base, 'El rechazo registrado es inmutable.')
    throw(:abort)
  end
end
