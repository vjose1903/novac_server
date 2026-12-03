class CreateConciliacionesBancarias < ActiveRecord::Migration[7.2]
  def change
    create_table :conciliaciones_bancarias do |t|
      t.references :cuenta_bancaria, null: false, index: false, foreign_key: { on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :cuenta_contable, null: false, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :periodo_fiscal, null: false, foreign_key: { on_delete: :restrict }
      t.references :usuario_creador, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.references :usuario_cerrador, foreign_key: { to_table: :users, on_delete: :restrict }
      t.references :usuario_cancelador, foreign_key: { to_table: :users, on_delete: :restrict }
      t.date :fecha_desde, null: false
      t.date :fecha_hasta, null: false
      t.decimal :saldo_inicial_extracto, precision: 20, scale: 6, null: false
      t.decimal :saldo_final_extracto, precision: 20, scale: 6, null: false
      t.decimal :saldo_libro_apertura_snapshot, precision: 20, scale: 6, null: false
      t.decimal :saldo_libro_inicial, precision: 20, scale: 6
      t.decimal :saldo_libro_final, precision: 20, scale: 6
      t.decimal :movimientos_gl_transito, precision: 20, scale: 6
      t.decimal :saldo_banco_ajustado, precision: 20, scale: 6
      t.decimal :diferencia_cierre, precision: 20, scale: 6
      t.string :estado, null: false, default: 'abierta'
      t.string :cuenta_bancaria_descripcion_snapshot, null: false
      t.string :numero_cuenta_snapshot, null: false
      t.string :divisa_codigo_snapshot, null: false
      t.string :cuenta_contable_codigo_snapshot, null: false
      t.string :cuenta_contable_descripcion_snapshot, null: false
      t.date :periodo_fecha_inicio_snapshot, null: false
      t.date :periodo_fecha_cierre_snapshot, null: false
      t.datetime :cerrada_at
      t.datetime :cancelada_at
      t.string :motivo_cancelacion, limit: 500
      t.timestamps
    end
    add_index :conciliaciones_bancarias, :cuenta_bancaria_id,
      unique: true, where: "estado = 'abierta'", name: 'idx_conciliaciones_bancarias_una_abierta'
    add_index :conciliaciones_bancarias, %i[cuenta_bancaria_id fecha_desde fecha_hasta],
      name: 'idx_conciliaciones_bancarias_rango'
    add_check_constraint :conciliaciones_bancarias,
      "fecha_desde <= fecha_hasta", name: 'chk_conciliaciones_bancarias_fechas'
    add_check_constraint :conciliaciones_bancarias,
      "estado IN ('abierta', 'cerrada', 'cancelada')", name: 'chk_conciliaciones_bancarias_estado'
    add_check_constraint :conciliaciones_bancarias,
      "(estado = 'abierta' AND usuario_cerrador_id IS NULL AND cerrada_at IS NULL AND usuario_cancelador_id IS NULL AND cancelada_at IS NULL AND motivo_cancelacion IS NULL) OR " \
      "(estado = 'cerrada' AND usuario_cerrador_id IS NOT NULL AND cerrada_at IS NOT NULL AND usuario_cancelador_id IS NULL AND cancelada_at IS NULL AND motivo_cancelacion IS NULL) OR " \
      "(estado = 'cancelada' AND usuario_cerrador_id IS NULL AND cerrada_at IS NULL AND usuario_cancelador_id IS NOT NULL AND cancelada_at IS NOT NULL AND motivo_cancelacion IS NOT NULL AND length(btrim(motivo_cancelacion)) > 0)",
      name: 'chk_conciliaciones_bancarias_cierre'
    add_check_constraint :conciliaciones_bancarias,
      "(estado = 'abierta' AND saldo_libro_inicial IS NULL AND saldo_libro_final IS NULL AND movimientos_gl_transito IS NULL AND saldo_banco_ajustado IS NULL AND diferencia_cierre IS NULL) OR " \
      "(estado = 'cerrada' AND saldo_libro_inicial IS NOT NULL AND saldo_libro_final IS NOT NULL AND movimientos_gl_transito IS NOT NULL AND saldo_banco_ajustado IS NOT NULL AND diferencia_cierre IS NOT NULL) OR " \
      "(estado = 'cancelada' AND saldo_libro_inicial IS NULL AND saldo_libro_final IS NULL AND movimientos_gl_transito IS NULL AND saldo_banco_ajustado IS NULL AND diferencia_cierre IS NULL)",
      name: 'chk_conciliaciones_bancarias_snapshots_cierre'

    create_table :partidas_extractos_bancarios do |t|
      t.references :conciliacion_bancaria, null: false,
        foreign_key: { to_table: :conciliaciones_bancarias, on_delete: :restrict }
      t.references :usuario_creador, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.date :fecha, null: false
      t.string :referencia, null: false, limit: 120
      t.string :descripcion, null: false, limit: 500
      t.decimal :monto, precision: 20, scale: 6, null: false
      t.timestamps
    end
    add_index :partidas_extractos_bancarios, %i[conciliacion_bancaria_id referencia],
      unique: true, name: 'idx_partidas_extracto_referencia'
    add_index :partidas_extractos_bancarios, %i[conciliacion_bancaria_id fecha],
      name: 'idx_partidas_extracto_fecha'
    add_check_constraint :partidas_extractos_bancarios, 'monto <> 0', name: 'chk_partida_extracto_monto'

    create_table :conciliaciones_bancarias_matches do |t|
      t.references :partida_extracto_bancario, null: false,
        index: false, foreign_key: { to_table: :partidas_extractos_bancarios, on_delete: :restrict }
      t.references :detalle_asiento_contable, null: false,
        index: false, foreign_key: { to_table: :detalles_asientos_contables, on_delete: :restrict }
      t.references :usuario, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.references :usuario_desvinculador, foreign_key: { to_table: :users, on_delete: :restrict }
      t.decimal :monto_snapshot, precision: 20, scale: 6, null: false
      t.date :fecha_extracto_snapshot, null: false
      t.date :fecha_libro_snapshot, null: false
      t.string :referencia_snapshot, null: false, limit: 120
      t.string :codigo_asiento_snapshot, null: false, limit: 120
      t.datetime :desvinculado_at
      t.timestamps
    end
    add_index :conciliaciones_bancarias_matches, :partida_extracto_bancario_id,
      unique: true, where: 'desvinculado_at IS NULL', name: 'idx_conciliacion_match_partida_activa'
    add_index :conciliaciones_bancarias_matches, :detalle_asiento_contable_id,
      unique: true, where: 'desvinculado_at IS NULL', name: 'idx_conciliacion_match_detalle_activo'
    add_index :conciliaciones_bancarias_matches, :partida_extracto_bancario_id,
      name: 'idx_conciliacion_match_historial_partida'
    add_check_constraint :conciliaciones_bancarias_matches,
      '(desvinculado_at IS NULL AND usuario_desvinculador_id IS NULL) OR ' \
      '(desvinculado_at IS NOT NULL AND usuario_desvinculador_id IS NOT NULL)',
      name: 'chk_conciliacion_match_desvinculacion'
  end
end
