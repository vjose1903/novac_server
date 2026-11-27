class UseHighPrecisionValuedInventoryMovements < ActiveRecord::Migration[7.2]
  def up
    change_column :apertura_inventario_detalles, :cantidad_base, :decimal, precision: 30, scale: 12, null: false
    change_column :apertura_inventario_detalles, :costo_unitario_funcional, :decimal, precision: 41, scale: 27, null: false
    change_column :saldos_inventario_valorizados, :cantidad_base, :decimal, precision: 30, scale: 12, default: 0, null: false
    change_column :movimientos_inventario_valorizados, :cantidad_base, :decimal, precision: 30, scale: 12, null: false
    change_column :movimientos_inventario_valorizados, :costo_unitario_funcional, :decimal, precision: 41, scale: 27, null: false
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Reducir la escala puede truncar cantidades y costos unitarios con precisión ampliada.'
  end
end
