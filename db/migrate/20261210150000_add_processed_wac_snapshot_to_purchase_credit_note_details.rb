class AddProcessedWacSnapshotToPurchaseCreditNoteDetails < ActiveRecord::Migration[7.2]
  def change
    add_reference :detalles_notas_credito_compras, :movimiento_wac_devolucion,
      foreign_key: { to_table: :movimientos_inventario_valorizados, on_delete: :restrict },
      index: { unique: true, name: 'idx_det_ncc_wac_devolucion_unico' }
  end
end
