class CreatePagosSuplidorLocalMixto < ActiveRecord::Migration[7.2]
  def up
    create_table :pagos_suplidor_local_mixto do |t|
      t.references :pago_factura, null: false, foreign_key: true, index: { unique: true }
      t.references :cuenta_bancaria, null: false, foreign_key: { to_table: :cuentas_bancarias }
      t.references :cuenta_contable_banco, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_pago_mixto_banco_gl' }
      t.references :cuenta_contable_efectivo, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_pago_mixto_efectivo_gl' }
      t.references :divisa, null: false, foreign_key: true
      t.decimal :monto_efectivo, :monto_transferencia, precision: 18, scale: 2, null: false
      t.date :fecha_efectiva, null: false
      t.string :codigo_divisa, null: false
      t.timestamps
    end
    add_check_constraint :pagos_suplidor_local_mixto, 'monto_efectivo > 0 AND monto_transferencia > 0 AND cuenta_contable_banco_id <> cuenta_contable_efectivo_id', name: 'chk_pago_suplidor_mixto_importes'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_pago_suplidor_local_mixto() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'La evidencia del pago mixto es inmutable';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER pago_suplidor_local_mixto_inmutable BEFORE UPDATE OR DELETE ON pagos_suplidor_local_mixto
      FOR EACH ROW EXECUTE FUNCTION proteger_pago_suplidor_local_mixto();
    SQL
  end

  def down
    execute 'DROP TRIGGER IF EXISTS pago_suplidor_local_mixto_inmutable ON pagos_suplidor_local_mixto'
    execute 'DROP FUNCTION IF EXISTS proteger_pago_suplidor_local_mixto()'
    drop_table :pagos_suplidor_local_mixto
  end
end
