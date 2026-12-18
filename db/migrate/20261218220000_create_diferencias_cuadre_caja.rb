class CreateDiferenciasCuadreCaja < ActiveRecord::Migration[7.2]
  def up
    create_table :diferencias_cuadre_caja do |t|
      t.references :cuadre_caja, null: false, foreign_key: true
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.references :cuenta_contable_caja, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_dif_caja_cuenta' }
      t.references :diferencia_original, foreign_key: { to_table: :diferencias_cuadre_caja }, index: { unique: true, name: 'idx_dif_caja_reversa' }
      t.integer :revision, null: false
      t.string :clase, null: false
      t.decimal :diferencia, precision: 18, scale: 2, null: false
      t.date :fecha_efectiva, null: false
      t.text :motivo
      t.jsonb :evidencia, null: false, default: {}
      t.timestamps
    end
    add_index :diferencias_cuadre_caja, [:cuadre_caja_id, :revision, :clase], unique: true, name: 'idx_dif_caja_revision'
    add_check_constraint :diferencias_cuadre_caja, "revision > 0 AND diferencia <> 0 AND ((clase = 'aprobacion' AND diferencia_original_id IS NULL) OR (clase = 'reversa' AND diferencia_original_id IS NOT NULL AND motivo IS NOT NULL AND length(trim(motivo)) > 0))", name: 'chk_dif_caja_clase'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_diferencia_cuadre_caja() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'La evidencia contable de caja es inmutable';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER diferencia_cuadre_caja_inmutable BEFORE UPDATE OR DELETE ON diferencias_cuadre_caja
      FOR EACH ROW EXECUTE FUNCTION proteger_diferencia_cuadre_caja();
    SQL
  end

  def down
    execute 'DROP TRIGGER IF EXISTS diferencia_cuadre_caja_inmutable ON diferencias_cuadre_caja'
    execute 'DROP FUNCTION IF EXISTS proteger_diferencia_cuadre_caja()'
    drop_table :diferencias_cuadre_caja
  end
end
