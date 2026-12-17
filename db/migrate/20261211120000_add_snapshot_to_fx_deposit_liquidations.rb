class AddSnapshotToFxDepositLiquidations < ActiveRecord::Migration[7.1]
  def up
    # La migración 20261210170000 ya crea estas columnas en la ruta completa.
    add_column :liquidaciones_depositos, :snapshot_monetario, :jsonb, null: false, default: {}, if_not_exists: true
    add_column :reversiones_liquidaciones_depositos, :snapshot_monetario, :jsonb, null: false, default: {}, if_not_exists: true
  end

  def down
    # Las columnas pertenecen a 20261210170000 y se conservan al revertir solo esta migración.
  end
end
