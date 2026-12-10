class CreateInventoryShortfallSubledger < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_inventario_costeo, :orden_regularizacion_faltantes, :string
    add_column :configuraciones_inventario_costeo, :tratamiento_faltantes_cierre, :string
    add_check_constraint :configuraciones_inventario_costeo,
      "orden_regularizacion_faltantes IS NULL OR orden_regularizacion_faltantes IN ('mas_antiguo_primero', 'mas_reciente_primero')",
      name: 'config_inventario_orden_faltantes_valido'
    add_check_constraint :configuraciones_inventario_costeo,
      "tratamiento_faltantes_cierre IS NULL OR tratamiento_faltantes_cierre IN ('bloquear_cierre_con_faltantes', 'arrastrar_faltantes_abiertos')",
      name: 'config_inventario_cierre_faltantes_valido'

    create_table :faltantes_inventario_valorizados do |t|
      t.references :articulo, null: false, foreign_key: true
      t.references :movimiento_fisico, null: false,
        foreign_key: { to_table: :movimientos_inventarios }
      t.references :reversa_de,
        foreign_key: { to_table: :faltantes_inventario_valorizados, on_delete: :restrict }
      t.references :user, null: false, foreign_key: true
      t.references :origen, polymorphic: true, null: false
      t.references :origen_detalle, polymorphic: true, null: false
      t.date :fecha_efectiva, null: false
      t.decimal :cantidad_solicitada_base, precision: 30, scale: 12, null: false
      t.decimal :cantidad_cubierta_fisica_base, precision: 30, scale: 12, null: false
      t.decimal :cantidad_faltante_base, precision: 30, scale: 12, null: false
      t.string :politica_snapshot, null: false
      t.string :orden_regularizacion_snapshot, null: false
      t.string :tratamiento_cierre_snapshot, null: false
      t.string :tipo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end

    add_index :faltantes_inventario_valorizados, :request_key, unique: true,
      name: 'idx_faltantes_inv_val_request_key'
    add_index :faltantes_inventario_valorizados, :movimiento_fisico_id, unique: true,
      where: "tipo = 'faltante'", name: 'idx_faltante_inv_movimiento_unico'
    add_index :faltantes_inventario_valorizados, [:articulo_id, :fecha_efectiva, :id],
      name: 'idx_faltantes_inv_val_art_fecha'
    add_check_constraint :faltantes_inventario_valorizados, <<~SQL.squish,
      (tipo = 'faltante' AND reversa_de_id IS NULL AND cantidad_solicitada_base > 0 AND
        cantidad_cubierta_fisica_base >= 0 AND cantidad_faltante_base > 0 AND
        cantidad_cubierta_fisica_base < cantidad_solicitada_base AND
        cantidad_faltante_base = cantidad_solicitada_base - cantidad_cubierta_fisica_base) OR
      (tipo = 'reversa' AND reversa_de_id IS NOT NULL AND cantidad_solicitada_base = 0 AND
        cantidad_cubierta_fisica_base = 0 AND cantidad_faltante_base > 0)
    SQL
      name: 'faltante_inventario_cantidades_validas'
    add_check_constraint :faltantes_inventario_valorizados,
      "tipo IN ('faltante', 'reversa')",
      name: 'faltante_inventario_tipo_valido'
    add_check_constraint :faltantes_inventario_valorizados,
      "politica_snapshot = 'permitir_costo_provisional_cero'",
      name: 'faltante_inventario_politica_snapshot_valida'
    add_check_constraint :faltantes_inventario_valorizados,
      "orden_regularizacion_snapshot IN ('mas_antiguo_primero', 'mas_reciente_primero')",
      name: 'faltante_inventario_orden_snapshot_valido'
    add_check_constraint :faltantes_inventario_valorizados,
      "tratamiento_cierre_snapshot IN ('bloquear_cierre_con_faltantes', 'arrastrar_faltantes_abiertos')",
      name: 'faltante_inventario_cierre_snapshot_valido'

    create_table :asignaciones_regularizacion_faltantes do |t|
      t.references :faltante_inventario_valorizado, null: false,
        foreign_key: { to_table: :faltantes_inventario_valorizados, on_delete: :restrict }
      t.references :movimiento_compra_valorizado, null: false,
        foreign_key: { to_table: :movimientos_inventario_valorizados, on_delete: :restrict }
      t.references :reversa_de,
        foreign_key: { to_table: :asignaciones_regularizacion_faltantes, on_delete: :restrict }
      t.references :user, null: false, foreign_key: true
      t.references :cuenta_contable_inventario,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_contable_costo_ventas,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :contabilizacion_automatica,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.date :fecha_efectiva, null: false
      t.string :tipo, null: false
      t.decimal :cantidad_base, precision: 30, scale: 12, null: false
      t.decimal :costo_unitario_funcional_snapshot, precision: 24, scale: 10, null: false
      t.decimal :valor_wac_snapshot, precision: 24, scale: 8, null: false
      t.decimal :valor_funcional_contable_snapshot, precision: 20, scale: 6, null: false
      t.boolean :contabilidad_habilitada_snapshot, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end

    add_index :asignaciones_regularizacion_faltantes, :request_key, unique: true,
      name: 'idx_asig_regularizacion_faltante_request'
    add_index :asignaciones_regularizacion_faltantes,
      [:faltante_inventario_valorizado_id, :movimiento_compra_valorizado_id, :tipo], unique: true,
      name: 'idx_asig_faltante_compra_unica'
    add_index :asignaciones_regularizacion_faltantes, :reversa_de_id, unique: true,
      where: 'reversa_de_id IS NOT NULL', name: 'idx_asig_regularizacion_reversa_unica'
    add_index :asignaciones_regularizacion_faltantes, :contabilizacion_automatica_id, unique: true,
      where: "tipo = 'regularizacion' AND contabilizacion_automatica_id IS NOT NULL",
      name: 'idx_asig_regularizacion_posting_unico'
    add_index :asignaciones_regularizacion_faltantes, :cabeza_asiento_contable_id, unique: true,
      where: "tipo = 'regularizacion' AND cabeza_asiento_contable_id IS NOT NULL",
      name: 'idx_asig_regularizacion_asiento_unico'
    add_check_constraint :asignaciones_regularizacion_faltantes,
      'cantidad_base > 0 AND costo_unitario_funcional_snapshot > 0 AND valor_wac_snapshot > 0 AND valor_funcional_contable_snapshot >= 0',
      name: 'asig_regularizacion_faltante_valores_positivos'
    add_check_constraint :asignaciones_regularizacion_faltantes,
      "(tipo = 'regularizacion' AND reversa_de_id IS NULL) OR (tipo = 'reversa' AND reversa_de_id IS NOT NULL)",
      name: 'asig_regularizacion_faltante_tipo_reversa_valido'
    add_check_constraint :asignaciones_regularizacion_faltantes, <<~SQL.squish,
      (contabilidad_habilitada_snapshot = TRUE AND valor_funcional_contable_snapshot > 0 AND
        cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL AND
        contabilizacion_automatica_id IS NOT NULL AND cabeza_asiento_contable_id IS NOT NULL) OR
      (contabilidad_habilitada_snapshot = FALSE AND valor_funcional_contable_snapshot = 0 AND
        cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL AND
        contabilizacion_automatica_id IS NULL AND cabeza_asiento_contable_id IS NULL)
    SQL
      name: 'asig_regularizacion_faltante_snapshot_contable_consistente'
  end
end
