class AddBankAccountToFxReceiptTenders < ActiveRecord::Migration[7.2]
  def change
    add_reference :tenders_recibo_divisas, :cuenta_bancaria,
      foreign_key: { on_delete: :restrict }
    add_reference :tenders_recibo_divisas, :cuenta_contable,
      foreign_key: { on_delete: :restrict }
    add_column :tenders_recibo_divisas, :cuenta_contable_codigo_snapshot, :string, limit: 80

    add_index :tenders_recibo_divisas, :cuenta_bancaria_id,
      name: 'idx_tender_recibo_divisa_cuenta_bancaria'
    add_check_constraint :tenders_recibo_divisas,
      "(cuenta_bancaria_id IS NULL AND cuenta_contable_id IS NULL AND cuenta_contable_codigo_snapshot IS NULL) OR (cuenta_bancaria_id IS NOT NULL AND cuenta_contable_id IS NOT NULL AND length(trim(cuenta_contable_codigo_snapshot)) > 0)",
      name: 'tender_recibo_divisa_cuenta_snapshot_valido'
  end
end
