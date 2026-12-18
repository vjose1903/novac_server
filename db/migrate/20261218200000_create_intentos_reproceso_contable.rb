class CreateIntentosReprocesoContable < ActiveRecord::Migration[7.2]
  def change
    create_table :intentos_reproceso_contable do |t|
      t.references :contabilizacion_automatica, null: false, foreign_key: { to_table: :contabilizaciones_automaticas }, index: { name: 'idx_reproceso_evento' }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.references :cabeza_asiento_contable, foreign_key: true, index: { name: 'idx_reproceso_asiento' }
      t.string :resultado, null: false
      t.text :detalle
      t.timestamps
    end
    add_check_constraint :intentos_reproceso_contable, "resultado IN ('procesado', 'fallido')", name: 'chk_reproceso_resultado'
    reversible do |dir|
      dir.up do
        execute <<~SQL
          CREATE OR REPLACE FUNCTION proteger_intento_reproceso_contable() RETURNS trigger AS $$
          BEGIN
            RAISE EXCEPTION 'La evidencia de reproceso es inmutable';
          END;
          $$ LANGUAGE plpgsql;
          CREATE TRIGGER intentos_reproceso_contable_inmutable
          BEFORE UPDATE OR DELETE ON intentos_reproceso_contable
          FOR EACH ROW EXECUTE FUNCTION proteger_intento_reproceso_contable();
        SQL
      end
      dir.down do
        execute 'DROP TRIGGER IF EXISTS intentos_reproceso_contable_inmutable ON intentos_reproceso_contable'
        execute 'DROP FUNCTION IF EXISTS proteger_intento_reproceso_contable()'
      end
    end
  end
end
