class AddFunctionalCurrencySnapshotToTransfers < ActiveRecord::Migration[7.2]
  def change
    add_column :transferencias, :es_moneda_funcional_snapshot, :boolean, null: true
  end
end
