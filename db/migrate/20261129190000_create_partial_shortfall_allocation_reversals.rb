class CreatePartialShortfallAllocationReversals < ActiveRecord::Migration[7.2]
  def change
    create_table :reversiones_asignaciones_regularizacion_faltantes do |t|
      t.references :asignacion_regularizacion_faltante, null: false,
        foreign_key: { to_table: :asignaciones_regularizacion_faltantes, on_delete: :restrict }
      t.references :asignacion_faltante_nota_credito, null: false,
        foreign_key: { to_table: :asignaciones_faltantes_notas_credito, on_delete: :restrict }
      t.references :movimiento_fisico,
        index: false, foreign_key: { to_table: :movimientos_inventarios, on_delete: :restrict }
      t.references :movimiento_wac,
        index: false, foreign_key: { to_table: :movimientos_inventario_valorizados, on_delete: :restrict }
      t.references :contabilizacion_automatica,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.references :cuenta_contable_inventario,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_contable_costo_ventas,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :user, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.date :fecha_nota_snapshot, null: false
      t.string :estado, null: false
      t.decimal :cantidad_base, precision: 30, scale: 12, null: false
      t.decimal :costo_unitario_funcional_snapshot, precision: 41, scale: 27, null: false
      t.decimal :valor_wac_snapshot, precision: 24, scale: 8, null: false
      t.decimal :valor_funcional_cogs_snapshot, precision: 20, scale: 6, null: false
      t.boolean :contabilidad_habilitada_snapshot, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end

    add_reference :movimientos_inventarios, :reversion_asignacion_regularizacion_faltante,
      index: false, foreign_key: { to_table: :reversiones_asignaciones_regularizacion_faltantes, on_delete: :restrict }
    add_reference :movimientos_inventario_valorizados, :reversion_asignacion_regularizacion_faltante,
      index: false, foreign_key: { to_table: :reversiones_asignaciones_regularizacion_faltantes, on_delete: :restrict }

    add_index :reversiones_asignaciones_regularizacion_faltantes, :request_key, unique: true,
      name: 'idx_rev_asig_regularizacion_request'
    add_index :reversiones_asignaciones_regularizacion_faltantes, :asignacion_faltante_nota_credito_id,
      unique: true, name: 'idx_rev_asig_regularizacion_nc_unica'
    add_index :reversiones_asignaciones_regularizacion_faltantes, :movimiento_fisico_id,
      unique: true, where: 'movimiento_fisico_id IS NOT NULL', name: 'idx_rev_asig_regularizacion_fisico_unico'
    add_index :reversiones_asignaciones_regularizacion_faltantes, :movimiento_wac_id,
      unique: true, where: 'movimiento_wac_id IS NOT NULL', name: 'idx_rev_asig_regularizacion_wac_unico'
    add_index :movimientos_inventarios, :reversion_asignacion_regularizacion_faltante_id,
      unique: true, where: 'reversion_asignacion_regularizacion_faltante_id IS NOT NULL',
      name: 'idx_mov_fisico_rev_asig_regularizacion_unica'
    add_index :movimientos_inventario_valorizados, :reversion_asignacion_regularizacion_faltante_id,
      unique: true, where: 'reversion_asignacion_regularizacion_faltante_id IS NOT NULL',
      name: 'idx_mov_wac_rev_asig_regularizacion_unica'

    add_check_constraint :reversiones_asignaciones_regularizacion_faltantes,
      "estado IN ('pendiente', 'sellada')", name: 'rev_asig_regularizacion_estado_valido'
    add_check_constraint :reversiones_asignaciones_regularizacion_faltantes,
      'cantidad_base > 0 AND costo_unitario_funcional_snapshot >= 0 AND valor_wac_snapshot >= 0 AND valor_funcional_cogs_snapshot >= 0',
      name: 'rev_asig_regularizacion_importes_validos'
    add_check_constraint :reversiones_asignaciones_regularizacion_faltantes, <<~SQL.squish,
      (estado = 'pendiente' AND movimiento_fisico_id IS NULL AND movimiento_wac_id IS NULL AND
        contabilizacion_automatica_id IS NULL AND cabeza_asiento_contable_id IS NULL AND
        ((contabilidad_habilitada_snapshot = TRUE AND valor_funcional_cogs_snapshot > 0 AND
          cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL) OR
         (contabilidad_habilitada_snapshot = FALSE AND valor_funcional_cogs_snapshot = 0 AND
          cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL))) OR
      (estado = 'sellada' AND movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND
        ((contabilidad_habilitada_snapshot = TRUE AND valor_funcional_cogs_snapshot > 0 AND
          contabilizacion_automatica_id IS NOT NULL AND cabeza_asiento_contable_id IS NOT NULL AND
          cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL) OR
         (contabilidad_habilitada_snapshot = FALSE AND valor_funcional_cogs_snapshot = 0 AND
          contabilizacion_automatica_id IS NULL AND cabeza_asiento_contable_id IS NULL AND
          cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL)))
    SQL
      name: 'rev_asig_regularizacion_snapshot_coherente'
    add_check_constraint :reversiones_asignaciones_regularizacion_faltantes,
      'valor_funcional_cogs_snapshot = 0 OR valor_funcional_cogs_snapshot = round(valor_funcional_cogs_snapshot, 6)',
      name: 'rev_asig_regularizacion_gl_precision'
    add_check_constraint :movimientos_inventarios,
      'reversion_asignacion_regularizacion_faltante_id IS NULL OR reversa_de_id IS NULL',
      name: 'mov_fisico_rev_parcial_no_total'
    add_check_constraint :movimientos_inventario_valorizados,
      'reversion_asignacion_regularizacion_faltante_id IS NULL OR reversa_de_id IS NULL',
      name: 'mov_wac_rev_parcial_no_total'
  end
end
