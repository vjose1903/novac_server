class CreateShortfallCreditNoteAllocations < ActiveRecord::Migration[7.2]
  def change
    create_table :asignaciones_faltantes_notas_credito do |t|
      t.references :nota, null: false, foreign_key: { on_delete: :restrict }
      t.references :detalle_factura_nota, null: false,
        foreign_key: { on_delete: :restrict }
      t.references :faltante_inventario_valorizado, null: false,
        foreign_key: { to_table: :faltantes_inventario_valorizados, on_delete: :restrict }
      t.references :asignacion_regularizacion_faltante,
        foreign_key: { to_table: :asignaciones_regularizacion_faltantes, on_delete: :restrict }
      t.references :reversa_de,
        foreign_key: { to_table: :asignaciones_faltantes_notas_credito, on_delete: :restrict }
      t.references :movimiento_fisico,
        foreign_key: { to_table: :movimientos_inventarios, on_delete: :restrict }
      t.references :movimiento_wac,
        foreign_key: { to_table: :movimientos_inventario_valorizados, on_delete: :restrict }
      t.references :cuenta_contable_inventario,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_contable_costo_ventas,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :user, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.string :tipo, null: false
      t.string :segmento, null: false
      t.decimal :cantidad_base, precision: 30, scale: 12, null: false
      t.decimal :valor_wac_snapshot, precision: 24, scale: 8, null: false
      t.decimal :valor_funcional_cogs_snapshot, precision: 20, scale: 6, null: false
      t.boolean :contabilidad_habilitada_snapshot, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end

    add_index :asignaciones_faltantes_notas_credito, :request_key, unique: true,
      name: 'idx_asig_faltantes_nota_credito_request'
    add_index :asignaciones_faltantes_notas_credito, :reversa_de_id, unique: true,
      where: 'reversa_de_id IS NOT NULL', name: 'idx_asig_faltante_nc_reversa_unica'
    add_index :asignaciones_faltantes_notas_credito,
      [:nota_id, :detalle_factura_nota_id, :faltante_inventario_valorizado_id, :segmento], unique: true,
      where: "tipo = 'asignacion' AND asignacion_regularizacion_faltante_id IS NULL",
      name: 'idx_asig_faltante_nc_nota_tramo_unico'
    add_index :asignaciones_faltantes_notas_credito,
      [:nota_id, :detalle_factura_nota_id, :faltante_inventario_valorizado_id, :segmento, :asignacion_regularizacion_faltante_id], unique: true,
      where: "tipo = 'asignacion' AND asignacion_regularizacion_faltante_id IS NOT NULL",
      name: 'idx_asig_faltante_nc_nota_regularizacion_unica'
    add_index :asignaciones_faltantes_notas_credito, :movimiento_fisico_id, unique: true,
      where: 'movimiento_fisico_id IS NOT NULL', name: 'idx_asig_faltante_nc_fisico_unico'
    add_index :asignaciones_faltantes_notas_credito, :movimiento_wac_id, unique: true,
      where: 'movimiento_wac_id IS NOT NULL', name: 'idx_asig_faltante_nc_wac_unico'

    add_check_constraint :asignaciones_faltantes_notas_credito,
      "tipo IN ('asignacion', 'reversa')", name: 'asig_faltante_nc_tipo_valido'
    add_check_constraint :asignaciones_faltantes_notas_credito,
      "segmento IN ('cubierto_wac', 'pendiente_no_entregado', 'regularizado')",
      name: 'asig_faltante_nc_segmento_valido'
    add_check_constraint :asignaciones_faltantes_notas_credito, <<~SQL.squish,
      cantidad_base > 0 AND valor_wac_snapshot >= 0 AND valor_funcional_cogs_snapshot >= 0 AND
      ((tipo = 'asignacion' AND reversa_de_id IS NULL) OR (tipo = 'reversa' AND reversa_de_id IS NOT NULL)) AND
      ((segmento = 'pendiente_no_entregado' AND asignacion_regularizacion_faltante_id IS NULL AND
        movimiento_fisico_id IS NULL AND movimiento_wac_id IS NULL AND valor_wac_snapshot = 0 AND
        valor_funcional_cogs_snapshot = 0 AND cuenta_contable_inventario_id IS NULL AND
        cuenta_contable_costo_ventas_id IS NULL) OR
       (segmento = 'cubierto_wac' AND asignacion_regularizacion_faltante_id IS NULL AND
        movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND valor_wac_snapshot > 0) OR
       (segmento = 'regularizado' AND asignacion_regularizacion_faltante_id IS NOT NULL AND
        movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND valor_wac_snapshot > 0))
    SQL
      name: 'asig_faltante_nc_snapshot_coherente'
    add_check_constraint :asignaciones_faltantes_notas_credito, <<~SQL.squish,
      (segmento = 'pendiente_no_entregado' AND valor_funcional_cogs_snapshot = 0 AND
        cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL) OR
      (segmento <> 'pendiente_no_entregado' AND contabilidad_habilitada_snapshot = FALSE AND valor_funcional_cogs_snapshot = 0 AND
        cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL) OR
      (segmento <> 'pendiente_no_entregado' AND contabilidad_habilitada_snapshot = TRUE AND
        valor_funcional_cogs_snapshot > 0 AND cuenta_contable_inventario_id IS NOT NULL AND
        cuenta_contable_costo_ventas_id IS NOT NULL)
    SQL
      name: 'asig_faltante_nc_cuentas_contables_coherentes'
  end
end
