class CreateEvidenciasUltimoCosto < ActiveRecord::Migration[7.2]
  def up
    create_table :evidencias_ultimo_costo do |t|
      t.references :politica_ultimo_costo, null: false, foreign_key: { to_table: :politicas_ultimo_costo }
      t.references :faltante_inventario_valorizado, null: false, foreign_key: { to_table: :faltantes_inventario_valorizados },
        index: { name: 'idx_evidencia_ultimo_costo_faltante' }
      t.references :movimiento_fuente, null: false, foreign_key: { to_table: :movimientos_inventario_valorizados },
        index: { name: 'idx_evidencia_ultimo_costo_fuente' }
      t.references :asignacion_regularizacion_faltante, foreign_key: { to_table: :asignaciones_regularizacion_faltantes },
        index: { name: 'idx_evidencia_ultimo_costo_regularizacion' }
      t.references :asignacion_faltante_nota_credito, foreign_key: { to_table: :asignaciones_faltantes_notas_credito },
        index: { name: 'idx_evidencia_ultimo_costo_nota' }
      t.references :reversa_de, foreign_key: { to_table: :evidencias_ultimo_costo }, index: { unique: true }
      t.references :contabilizacion_automatica, null: false, foreign_key: { to_table: :contabilizaciones_automaticas }, index: { unique: true }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :tipo, null: false
      t.date :fecha_efectiva, null: false
      t.decimal :cantidad_base, precision: 30, scale: 12, null: false
      t.decimal :costo_unitario_snapshot, precision: 40, scale: 27, null: false
      t.decimal :provisional_snapshot, precision: 24, scale: 6, null: false
      t.decimal :real_snapshot, precision: 24, scale: 6, null: false
      t.jsonb :fuente_snapshot, null: false
      t.string :request_key, null: false
      t.string :fingerprint, null: false
      t.timestamps
    end
    add_index :evidencias_ultimo_costo, :request_key, unique: true
    add_index :evidencias_ultimo_costo, :faltante_inventario_valorizado_id, unique: true,
      where: "tipo = 'provisional'", name: 'idx_ultimo_costo_provisional_unico'
    add_index :evidencias_ultimo_costo, :asignacion_regularizacion_faltante_id, unique: true,
      where: "tipo = 'regularizacion'", name: 'idx_ultimo_costo_regularizacion_unica'
    add_index :evidencias_ultimo_costo, :asignacion_faltante_nota_credito_id, unique: true,
      where: "tipo = 'nota_pendiente'", name: 'idx_ultimo_costo_nota_unica'
    add_check_constraint :evidencias_ultimo_costo, "cantidad_base > 0 AND costo_unitario_snapshot > 0 AND provisional_snapshot > 0 AND real_snapshot >= 0",
      name: 'ultimo_costo_importes_validos'
    add_check_constraint :evidencias_ultimo_costo, <<~SQL.squish, name: 'ultimo_costo_vinculos_validos'
      (tipo = 'provisional' AND asignacion_regularizacion_faltante_id IS NULL AND asignacion_faltante_nota_credito_id IS NULL AND reversa_de_id IS NULL AND real_snapshot = 0) OR
      (tipo = 'regularizacion' AND asignacion_regularizacion_faltante_id IS NOT NULL AND asignacion_faltante_nota_credito_id IS NULL AND reversa_de_id IS NULL AND real_snapshot > 0) OR
      (tipo = 'nota_pendiente' AND asignacion_regularizacion_faltante_id IS NULL AND asignacion_faltante_nota_credito_id IS NOT NULL AND reversa_de_id IS NULL AND real_snapshot = 0) OR
      (tipo = 'reversa' AND asignacion_regularizacion_faltante_id IS NULL AND asignacion_faltante_nota_credito_id IS NULL AND reversa_de_id IS NOT NULL)
    SQL
    remove_check_constraint :faltantes_inventario_valorizados, name: 'faltante_inventario_politica_snapshot_valida'
    add_check_constraint :faltantes_inventario_valorizados,
      "politica_snapshot IN ('permitir_costo_provisional_cero', 'permitir_con_ultimo_costo')",
      name: 'faltante_inventario_politica_snapshot_valida'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_evidencia_ultimo_costo() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'La evidencia de último costo es inmutable';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER evidencia_ultimo_costo_inmutable BEFORE UPDATE OR DELETE ON evidencias_ultimo_costo
        FOR EACH ROW EXECUTE FUNCTION proteger_evidencia_ultimo_costo();
    SQL
  end

  def down
    execute 'DROP TRIGGER IF EXISTS evidencia_ultimo_costo_inmutable ON evidencias_ultimo_costo'
    execute 'DROP FUNCTION IF EXISTS proteger_evidencia_ultimo_costo()'
    remove_check_constraint :faltantes_inventario_valorizados, name: 'faltante_inventario_politica_snapshot_valida'
    add_check_constraint :faltantes_inventario_valorizados,
      "politica_snapshot = 'permitir_costo_provisional_cero'", name: 'faltante_inventario_politica_snapshot_valida'
    drop_table :evidencias_ultimo_costo
  end
end
