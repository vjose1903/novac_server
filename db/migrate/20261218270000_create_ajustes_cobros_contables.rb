class CreateAjustesCobrosContables < ActiveRecord::Migration[7.2]
  def up
    create_table :ajustes_cobros_contables do |t|
      t.references :cabecera_factura, null: false, foreign_key: true
      t.references :cliente, null: false, foreign_key: true
      t.references :divisa, null: false, foreign_key: true
      t.references :detalle_asiento_factura, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: { name: 'idx_ajuste_cobro_detalle_factura' }
      t.references :cuenta_contable_documento, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_ajuste_cobro_cuenta_documento' }
      t.references :cuenta_contable_descuento, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_ajuste_cobro_cuenta_descuento' }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.date :fecha_efectiva, null: false
      t.decimal :monto, :saldo_documento_anterior, :saldo_documento_posterior, precision: 18, scale: 2, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.text :evidencia, :motivo, null: false
      t.timestamps
    end
    add_index :ajustes_cobros_contables, :request_key, unique: true, name: 'idx_ajuste_cobro_request'
    add_check_constraint :ajustes_cobros_contables, 'monto > 0 AND saldo_documento_anterior - monto = saldo_documento_posterior AND saldo_documento_posterior >= 0', name: 'chk_ajuste_cobro_importes'
    create_table :reversiones_ajustes_cobros_contables do |t|
      t.references :ajuste_cobro_contable, null: false, foreign_key: { to_table: :ajustes_cobros_contables }, index: { unique: true, name: 'idx_reversion_ajuste_cobro' }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.date :fecha_efectiva, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.text :motivo, :evidencia, null: false
      t.timestamps
    end
    add_index :reversiones_ajustes_cobros_contables, :request_key, unique: true, name: 'idx_reversion_ajuste_cobro_request'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_ajuste_cobro_contable() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'Los ajustes de cobro y sus reversas son inmutables';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER ajuste_cobro_contable_inmutable BEFORE UPDATE OR DELETE ON ajustes_cobros_contables
      FOR EACH ROW EXECUTE FUNCTION proteger_ajuste_cobro_contable();
      CREATE TRIGGER reversion_ajuste_cobro_contable_inmutable BEFORE UPDATE OR DELETE ON reversiones_ajustes_cobros_contables
      FOR EACH ROW EXECUTE FUNCTION proteger_ajuste_cobro_contable();
    SQL
  end

  def down
    drop_table :reversiones_ajustes_cobros_contables
    drop_table :ajustes_cobros_contables
    execute 'DROP FUNCTION IF EXISTS proteger_ajuste_cobro_contable()'
  end
end
