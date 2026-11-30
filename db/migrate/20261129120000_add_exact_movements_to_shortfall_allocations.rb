class AddExactMovementsToShortfallAllocations < ActiveRecord::Migration[7.2]
  def change
    add_reference :asignaciones_regularizacion_faltantes, :movimiento_fisico,
      foreign_key: { to_table: :movimientos_inventarios, on_delete: :restrict }
    add_reference :asignaciones_regularizacion_faltantes, :movimiento_wac,
      foreign_key: { to_table: :movimientos_inventario_valorizados, on_delete: :restrict }

    add_index :asignaciones_regularizacion_faltantes, :movimiento_fisico_id, unique: true,
      where: 'movimiento_fisico_id IS NOT NULL', name: 'idx_asig_regularizacion_mov_fisico_unico'
    add_index :asignaciones_regularizacion_faltantes, :movimiento_wac_id, unique: true,
      where: 'movimiento_wac_id IS NOT NULL', name: 'idx_asig_regularizacion_mov_wac_unico'
  end
end
