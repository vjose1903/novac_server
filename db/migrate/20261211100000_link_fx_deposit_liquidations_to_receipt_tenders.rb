class LinkFxDepositLiquidationsToReceiptTenders < ActiveRecord::Migration[7.1]
  def change
    add_reference :liquidaciones_depositos, :recibo_ingreso,
      foreign_key: { to_table: :recibos_ingresos }, index: true
    add_reference :liquidaciones_depositos, :tender_recibo_divisa,
      foreign_key: { to_table: :tenders_recibo_divisas }, index: { unique: true }

    add_check_constraint :liquidaciones_depositos,
      "(tipo_origen_snapshot = 'cobro_vinculado' AND recibo_ingreso_id IS NOT NULL AND tender_recibo_divisa_id IS NOT NULL) OR (tipo_origen_snapshot <> 'cobro_vinculado' AND recibo_ingreso_id IS NULL AND tender_recibo_divisa_id IS NULL)",
      name: 'liquidacion_deposito_fuente_recibo_coherente'
  end
end
