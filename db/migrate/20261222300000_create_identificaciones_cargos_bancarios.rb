class CreateIdentificacionesCargosBancarios < ActiveRecord::Migration[7.2]
  def up
    create_table :identificaciones_cargos_bancarios do |t|
      t.references :partida_extracto_bancario, null: false, foreign_key: { to_table: :partidas_extractos_bancarios }, index: { unique: true, name: 'idx_cargo_banco_partida' }
      t.references :detalle_asiento_contable, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: { name: 'idx_cargo_banco_detalle' }
      t.references :cuenta_contrapartida, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_cargo_banco_contrapartida' }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.string :tipo, null: false
      t.string :motivo, limit: 500, null: false
      t.string :request_key, null: false
      t.decimal :monto_snapshot, precision: 20, scale: 6, null: false
      t.date :fecha_libro, null: false
      t.string :codigo_asiento, null: false
      t.jsonb :clasificacion_snapshot, null: false
      t.timestamps
    end
    add_index :identificaciones_cargos_bancarios, :request_key, unique: true, name: 'idx_cargo_banco_clave'
    add_check_constraint :identificaciones_cargos_bancarios, "tipo IN ('comision', 'interes')", name: 'chk_cargo_banco_tipo'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_cargo_bancario() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'La identificación de cargo bancario es inmutable';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER cargo_bancario_inmutable BEFORE UPDATE OR DELETE ON identificaciones_cargos_bancarios
        FOR EACH ROW EXECUTE FUNCTION proteger_cargo_bancario();
    SQL
  end

  def down
    drop_table :identificaciones_cargos_bancarios
    execute 'DROP FUNCTION IF EXISTS proteger_cargo_bancario()'
  end
end
