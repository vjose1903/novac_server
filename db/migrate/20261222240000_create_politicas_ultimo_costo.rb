class CreatePoliticasUltimoCosto < ActiveRecord::Migration[7.2]
  def up
    create_table :politicas_ultimo_costo do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :motivo, null: false
      t.string :fuente, null: false
      t.string :sin_fuente, null: false
      t.references :cuenta_transitoria, null: false, foreign_key: { to_table: :cuentas_contables }
      t.references :cuenta_costo_ventas, null: false, foreign_key: { to_table: :cuentas_contables }
      t.jsonb :cuentas_snapshot, null: false
      t.string :diferencias, null: false
      t.string :reversas, null: false
      t.string :cierre, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :politicas_ultimo_costo, :version, unique: true
    add_index :politicas_ultimo_costo, :vigente_desde, unique: true
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_politica_ultimo_costo() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'La política de último costo publicada es inmutable';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER politica_ultimo_costo_inmutable BEFORE UPDATE OR DELETE ON politicas_ultimo_costo
        FOR EACH ROW EXECUTE FUNCTION proteger_politica_ultimo_costo();
    SQL
  end
  def down
    execute 'DROP TRIGGER IF EXISTS politica_ultimo_costo_inmutable ON politicas_ultimo_costo'
    execute 'DROP FUNCTION IF EXISTS proteger_politica_ultimo_costo()'
    drop_table :politicas_ultimo_costo
  end
end
