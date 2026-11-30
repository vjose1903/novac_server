class AddIndependentConduceCogsSnapshotToDetails < ActiveRecord::Migration[7.2]
  def change
    add_column :detalle_conduces, :cogs_conduce_independiente_snapshot, :string
    add_column :detalle_conduces, :contabilidad_habilitada_snapshot, :boolean
  end
end
