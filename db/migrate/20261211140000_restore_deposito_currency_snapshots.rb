class RestoreDepositoCurrencySnapshots < ActiveRecord::Migration[7.1]
  TABLE = :depositos

  def up
    add_column TABLE, :es_moneda_funcional_snapshot, :boolean unless column_exists?(TABLE, :es_moneda_funcional_snapshot)
    add_column TABLE, :divisa_codigo_snapshot, :string unless column_exists?(TABLE, :divisa_codigo_snapshot)
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'La reparación de snapshots de depósito no debe revertir columnas definidas por la migración histórica.'
  end
end
