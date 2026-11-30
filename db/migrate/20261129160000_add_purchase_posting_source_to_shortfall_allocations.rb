class AddPurchasePostingSourceToShortfallAllocations < ActiveRecord::Migration[7.2]
  def change
    add_reference :asignaciones_regularizacion_faltantes, :fuente_asiento_inventario_compra,
      foreign_key: { to_table: :fuentes_asiento_inventario_compras, on_delete: :restrict }
  end
end
