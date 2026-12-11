class CreateAtestacionesMonetariasDepositos < ActiveRecord::Migration[7.1]
  def up
    create_table :atestaciones_monetarias_depositos do |t|
      t.references :deposito, null: false, foreign_key: { on_delete: :restrict }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.boolean :es_moneda_funcional_snapshot, null: false
      t.references :moneda_funcional, null: false, foreign_key: { to_table: :divisas, on_delete: :restrict }
      t.integer :version, null: false, default: 1
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.string :divisa_codigo_snapshot, null: false, limit: 80
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional, precision: 20, scale: 6, null: false
      t.string :fuente_tasa, null: false
      t.string :referencia_evidencia, null: false, limit: 500
      t.string :motivo, null: false, limit: 500
      t.datetime :atestada_at, null: false
      t.string :request_key, null: false, limit: 200
      t.string :request_fingerprint, null: false, limit: 64
      t.timestamps
    end
    add_index :atestaciones_monetarias_depositos, %i[deposito_id version], unique: true, name: 'idx_atestaciones_monetarias_deposito_version'
    add_index :atestaciones_monetarias_depositos, :request_key, unique: true, name: 'idx_atestaciones_monetarias_deposito_request_key'
    add_check_constraint :atestaciones_monetarias_depositos,
      "fuente_tasa IN ('documento_original', 'soporte_bancario', 'declaracion_verificada')",
      name: 'chk_atestacion_monetaria_deposito_fuente'
    add_check_constraint :atestaciones_monetarias_depositos,
      'importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0',
      name: 'chk_atestacion_monetaria_deposito_importes'
    add_check_constraint :atestaciones_monetarias_depositos,
      "(es_moneda_funcional_snapshot AND divisa_id = moneda_funcional_id AND tasa_aplicada = 1) OR (NOT es_moneda_funcional_snapshot AND divisa_id <> moneda_funcional_id)",
      name: 'chk_atestacion_deposito_identidad_monetaria'
    execute <<~SQL
      CREATE FUNCTION rechazar_mutacion_atestacion_monetaria_deposito() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'atestaciones_monetarias_depositos es append-only';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER atestacion_monetaria_deposito_append_only
      BEFORE UPDATE OR DELETE ON atestaciones_monetarias_depositos
      FOR EACH ROW EXECUTE FUNCTION rechazar_mutacion_atestacion_monetaria_deposito();
    SQL
  end

  def down
    execute 'DROP TRIGGER IF EXISTS atestacion_monetaria_deposito_append_only ON atestaciones_monetarias_depositos'
    execute 'DROP FUNCTION IF EXISTS rechazar_mutacion_atestacion_monetaria_deposito()'
    drop_table :atestaciones_monetarias_depositos
  end
end
