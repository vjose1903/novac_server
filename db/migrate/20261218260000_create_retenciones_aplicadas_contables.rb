class CreateRetencionesAplicadasContables < ActiveRecord::Migration[7.2]
  def up
    create_table :retenciones_aplicadas_contables do |t|
      t.references :evidencia_fiscal, null: false, foreign_key: { to_table: :evidencias_fiscales }
      t.references :cabecera_factura, null: false, foreign_key: true
      t.references :detalle_asiento_factura, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: { name: 'idx_retencion_detalle_factura' }
      t.references :cuenta_contable_documento, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_retencion_cuenta_documento' }
      t.references :cuenta_contable_retencion, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_retencion_cuenta_fiscal' }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.string :tipo_tercero, :tipo, :tercero_type, :request_key, :request_fingerprint, null: false
      t.bigint :tercero_id, null: false
      t.string :codigo_isr
      t.date :fecha_efectiva, null: false
      t.decimal :monto, :saldo_documento_anterior, :saldo_documento_posterior, precision: 18, scale: 2, null: false
      t.text :evidencia, null: false
      t.timestamps
    end
    add_index :retenciones_aplicadas_contables, :request_key, unique: true, name: 'idx_retencion_aplicada_request'
    add_check_constraint :retenciones_aplicadas_contables, "tipo_tercero IN ('cliente','suplidor') AND tipo IN ('itbis','isr') AND monto > 0 AND saldo_documento_anterior - monto = saldo_documento_posterior AND saldo_documento_posterior >= 0", name: 'chk_retencion_aplicada_importes'
    create_table :reversiones_retenciones_aplicadas_contables do |t|
      t.references :retencion_aplicada_contable, null: false, foreign_key: { to_table: :retenciones_aplicadas_contables }, index: { unique: true, name: 'idx_reversion_retencion_origen' }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.date :fecha_efectiva, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.text :motivo, :evidencia, null: false
      t.timestamps
    end
    add_index :reversiones_retenciones_aplicadas_contables, :request_key, unique: true, name: 'idx_reversion_retencion_request'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_retencion_aplicada_contable() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'Las retenciones aplicadas y sus reversas son inmutables';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER retencion_aplicada_inmutable BEFORE UPDATE OR DELETE ON retenciones_aplicadas_contables
      FOR EACH ROW EXECUTE FUNCTION proteger_retencion_aplicada_contable();
      CREATE TRIGGER reversion_retencion_aplicada_inmutable BEFORE UPDATE OR DELETE ON reversiones_retenciones_aplicadas_contables
      FOR EACH ROW EXECUTE FUNCTION proteger_retencion_aplicada_contable();
    SQL
  end

  def down
    drop_table :reversiones_retenciones_aplicadas_contables
    drop_table :retenciones_aplicadas_contables
    execute 'DROP FUNCTION IF EXISTS proteger_retencion_aplicada_contable()'
  end
end
