class CreateSolicitudesContablesPendientes < ActiveRecord::Migration[7.2]
  def change
    create_table :solicitudes_contables_pendientes do |t|
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.string :idempotency_key, :fingerprint, :payload_fingerprint, :estado, null: false
      t.jsonb :payload, null: false
      t.date :fecha, null: false
      t.text :ultimo_error
      t.references :cabecera_factura, foreign_key: true
      t.datetime :resuelta_at
      t.timestamps
    end
    add_index :solicitudes_contables_pendientes, :idempotency_key, unique: true, name: 'idx_solicitud_contable_key'
    add_check_constraint :solicitudes_contables_pendientes, "estado IN ('pendiente', 'resuelta')", name: 'chk_solicitud_contable_estado'
    add_reference :intentos_reproceso_contable, :solicitud_contable_pendiente, null: true,
      foreign_key: { to_table: :solicitudes_contables_pendientes }, index: { name: 'idx_intento_solicitud' }
    change_column_null :intentos_reproceso_contable, :contabilizacion_automatica_id, true
    add_check_constraint :intentos_reproceso_contable,
      '(contabilizacion_automatica_id IS NULL) <> (solicitud_contable_pendiente_id IS NULL)', name: 'chk_intento_origen'
    reversible do |dir|
      dir.up do
        execute <<~SQL
          CREATE OR REPLACE FUNCTION proteger_solicitud_contable_pendiente() RETURNS trigger AS $$
          BEGIN
            IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'La solicitud contable es inmutable'; END IF;
            IF OLD.estado <> 'pendiente' OR NEW.estado <> 'resuelta' OR NEW.cabecera_factura_id IS NULL OR NEW.resuelta_at IS NULL OR
              (to_jsonb(NEW) - ARRAY['estado','cabecera_factura_id','resuelta_at','ultimo_error','updated_at']) IS DISTINCT FROM
              (to_jsonb(OLD) - ARRAY['estado','cabecera_factura_id','resuelta_at','ultimo_error','updated_at']) THEN
              RAISE EXCEPTION 'La identidad de la solicitud contable es inmutable';
            END IF;
            RETURN NEW;
          END;
          $$ LANGUAGE plpgsql;
          CREATE TRIGGER solicitud_contable_pendiente_inmutable BEFORE UPDATE OR DELETE ON solicitudes_contables_pendientes
          FOR EACH ROW EXECUTE FUNCTION proteger_solicitud_contable_pendiente();
        SQL
      end
      dir.down do
        execute 'DROP TRIGGER IF EXISTS solicitud_contable_pendiente_inmutable ON solicitudes_contables_pendientes'
        execute 'DROP FUNCTION IF EXISTS proteger_solicitud_contable_pendiente()'
      end
    end
  end
end
