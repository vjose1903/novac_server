class VincularSaldoFavorNotaVentaContado < ActiveRecord::Migration[7.2]
  def up
    add_reference :anticipos_contables, :nota_credito, foreign_key: { to_table: :notas },
      index: { unique: true, name: 'idx_anticipo_nota_credito' }
    change_column_null :anticipos_contables, :cuenta_contable_efectivo_id, true
    add_check_constraint :anticipos_contables,
      '(nota_credito_id IS NULL AND cuenta_contable_efectivo_id IS NOT NULL) OR ' \
      '(nota_credito_id IS NOT NULL AND cuenta_contable_efectivo_id IS NULL AND tipo = \'cliente\')',
      name: 'chk_anticipo_origen_nota'
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Existen saldos de notas de venta.' if
      select_value('SELECT 1 FROM anticipos_contables WHERE nota_credito_id IS NOT NULL LIMIT 1')
    remove_check_constraint :anticipos_contables, name: 'chk_anticipo_origen_nota'
    change_column_null :anticipos_contables, :cuenta_contable_efectivo_id, false
    remove_reference :anticipos_contables, :nota_credito, foreign_key: { to_table: :notas }
  end
end
