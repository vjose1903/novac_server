class AddSnapshotToFxDepositLiquidations < ActiveRecord::Migration[7.1]
  def change
    add_column :liquidaciones_depositos, :snapshot_monetario, :jsonb
    add_column :reversiones_liquidaciones_depositos, :snapshot_monetario, :jsonb
  end
end
