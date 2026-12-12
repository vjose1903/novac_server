class RestoreAtestacionesMonetariasDepositos < ActiveRecord::Migration[7.1]
  TABLE = :atestaciones_monetarias_depositos
  FUENTE_CHECK = 'chk_atestacion_monetaria_deposito_fuente'.freeze
  IMPORTE_CHECK = 'chk_atestacion_monetaria_deposito_importes'.freeze
  IDENTIDAD_CHECK = 'chk_atestacion_deposito_identidad_monetaria'.freeze

  def up
    unless table_exists?(TABLE)
      create_table TABLE do |t|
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
    end

    ensure_reference :deposito, :depositos
    ensure_reference :user, :users
    ensure_reference :moneda_funcional, :divisas
    ensure_reference :divisa, :divisas
    ensure_column :es_moneda_funcional_snapshot, :boolean, null: false
    ensure_column :version, :integer, null: false, default: 1
    ensure_column :divisa_codigo_snapshot, :string, null: false, limit: 80
    ensure_column :importe_divisa, :decimal, null: false, precision: 20, scale: 6
    ensure_column :tasa_aplicada, :decimal, null: false, precision: 20, scale: 10
    ensure_column :importe_funcional, :decimal, null: false, precision: 20, scale: 6
    ensure_column :fuente_tasa, :string, null: false
    ensure_column :referencia_evidencia, :string, null: false, limit: 500
    ensure_column :motivo, :string, null: false, limit: 500
    ensure_column :atestada_at, :datetime, null: false
    ensure_column :request_key, :string, null: false, limit: 200
    ensure_column :request_fingerprint, :string, null: false, limit: 64
    ensure_column :created_at, :datetime, null: false
    ensure_column :updated_at, :datetime, null: false

    add_index TABLE, %i[deposito_id version], unique: true, name: 'idx_atestaciones_monetarias_deposito_version' unless
      index_exists?(TABLE, %i[deposito_id version], name: 'idx_atestaciones_monetarias_deposito_version')
    add_index TABLE, :request_key, unique: true, name: 'idx_atestaciones_monetarias_deposito_request_key' unless
      index_exists?(TABLE, :request_key, name: 'idx_atestaciones_monetarias_deposito_request_key')
    add_check_constraint TABLE, "fuente_tasa IN ('documento_original', 'soporte_bancario', 'declaracion_verificada')",
      name: FUENTE_CHECK unless check_constraint_exists?(TABLE, name: FUENTE_CHECK)
    add_check_constraint TABLE, 'importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0',
      name: IMPORTE_CHECK unless check_constraint_exists?(TABLE, name: IMPORTE_CHECK)
    add_check_constraint TABLE,
      '(es_moneda_funcional_snapshot AND divisa_id = moneda_funcional_id AND tasa_aplicada = 1) OR (NOT es_moneda_funcional_snapshot AND divisa_id <> moneda_funcional_id)',
      name: IDENTIDAD_CHECK unless check_constraint_exists?(TABLE, name: IDENTIDAD_CHECK)

    execute <<~SQL
      CREATE OR REPLACE FUNCTION rechazar_mutacion_atestacion_monetaria_deposito() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'atestaciones_monetarias_depositos es append-only';
      END;
      $$ LANGUAGE plpgsql;
    SQL
    trigger_exists = select_value(<<~SQL).present?
      SELECT 1 FROM pg_trigger
      WHERE tgname = 'atestacion_monetaria_deposito_append_only'
        AND tgrelid = 'atestaciones_monetarias_depositos'::regclass
        AND NOT tgisinternal
    SQL
    unless trigger_exists
      execute <<~SQL
        CREATE TRIGGER atestacion_monetaria_deposito_append_only
        BEFORE UPDATE OR DELETE ON atestaciones_monetarias_depositos
        FOR EACH ROW EXECUTE FUNCTION rechazar_mutacion_atestacion_monetaria_deposito();
      SQL
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'La restauración de la tabla de atestaciones no debe eliminar evidencia monetaria.'
  end

  private

  def ensure_column(name, type, **options)
    add_column TABLE, name, type, **options unless column_exists?(TABLE, name)
  end

  def ensure_reference(name, target_table)
    column = "#{name}_id"
    ensure_column(column, :bigint, null: false)
    add_index TABLE, column unless index_exists?(TABLE, column)
    add_foreign_key TABLE, target_table, column: column, on_delete: :restrict unless
      foreign_key_exists?(TABLE, target_table, column: column)
  end
end
