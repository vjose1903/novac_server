class ChequeRecibido < ApplicationRecord
  self.table_name = 'cheques_recibidos'
  belongs_to :configuracion_cheques_recibidos, class_name: 'ConfiguracionChequesRecibidos'
  belongs_to :recibos_ingreso
  belongs_to :metodo_de_pago, class_name: 'MetodoDePago'
  belongs_to :detalle_asiento_contable
  belongs_to :cuenta_transitoria, class_name: 'CuentaContable'
  belongs_to :divisa
  belongs_to :user
  validates :numero, :banco, :fecha_cheque, :divisa_codigo_snapshot, presence: true
  validates :numero, length: { maximum: 100 }
  validates :banco, length: { maximum: 200 }
  validates :monto, numericality: { greater_than: 0 }
  before_update :inmutable
  before_destroy :inmutable

  private

  def inmutable
    errors.add(:base, 'La evidencia de cheque es inmutable.')
    throw(:abort)
  end
end
