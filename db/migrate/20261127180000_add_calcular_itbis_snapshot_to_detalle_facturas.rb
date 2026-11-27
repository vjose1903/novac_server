class AddCalcularItbisSnapshotToDetalleFacturas < ActiveRecord::Migration[5.2]
  def change
    add_column :detalle_facturas, :calcular_itbis_snapshot, :boolean
  end
end
