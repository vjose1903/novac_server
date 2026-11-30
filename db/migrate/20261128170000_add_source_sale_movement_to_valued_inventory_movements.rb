class AddSourceSaleMovementToValuedInventoryMovements < ActiveRecord::Migration[7.2]
  def change
    add_reference :movimientos_inventario_valorizados, :movimiento_venta_origen,
      foreign_key: { to_table: :movimientos_inventario_valorizados },
      index: { name: 'idx_mov_inv_valorizados_mov_venta_origen' }
  end
end
