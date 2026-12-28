class ExtendSolicitudesRecibos < ActiveRecord::Migration[7.2]
  def up
    add_column :solicitudes_contables_pendientes, :tipo_origen, :string, null: false, default: 'venta'
    add_reference :solicitudes_contables_pendientes, :recibos_ingreso, foreign_key: { to_table: :recibos_ingresos }, index: { name: 'idx_solicitud_recibo' }
    add_check_constraint :solicitudes_contables_pendientes, "tipo_origen IN ('venta','recibo')", name: 'chk_solicitud_tipo_origen'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_solicitud_contable_pendiente() RETURNS trigger AS $$
      BEGIN
        IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'La solicitud contable es inmutable'; END IF;
        IF OLD.estado <> 'pendiente' OR NEW.estado <> 'resuelta' OR NEW.resuelta_at IS NULL OR
          (NEW.tipo_origen = 'venta' AND (NEW.cabecera_factura_id IS NULL OR NEW.recibos_ingreso_id IS NOT NULL)) OR
          (NEW.tipo_origen = 'recibo' AND (NEW.recibos_ingreso_id IS NULL OR NEW.cabecera_factura_id IS NOT NULL)) OR
          (to_jsonb(NEW) - ARRAY['estado','cabecera_factura_id','recibos_ingreso_id','resuelta_at','ultimo_error','updated_at']) IS DISTINCT FROM
          (to_jsonb(OLD) - ARRAY['estado','cabecera_factura_id','recibos_ingreso_id','resuelta_at','ultimo_error','updated_at']) THEN
          RAISE EXCEPTION 'La identidad de la solicitud contable es inmutable';
        END IF;
        RETURN NEW;
      END;
      $$ LANGUAGE plpgsql;
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Conservar las solicitudes contables de recibos.'
  end
end
