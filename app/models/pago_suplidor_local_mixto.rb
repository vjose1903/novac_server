class PagoSuplidorLocalMixto < ApplicationRecord
  self.table_name = 'pagos_suplidor_local_mixto'

  belongs_to :pago_factura
  belongs_to :cuenta_bancaria
  belongs_to :cuenta_contable_banco, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_efectivo, class_name: 'CuentaContable'
  belongs_to :divisa
  validates :pago_factura_id, uniqueness: true
  validates :monto_efectivo, :monto_transferencia, numericality: { greater_than: 0 }
  validates :fecha_efectiva, :codigo_divisa, presence: true

  def readonly?
    persisted? || super
  end
end
