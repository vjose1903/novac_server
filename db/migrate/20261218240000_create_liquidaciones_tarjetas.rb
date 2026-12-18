class CreateLiquidacionesTarjetas < ActiveRecord::Migration[7.2]
  def up
    create_table :liquidaciones_tarjetas do |t|
      t.string :origen_type, null: false
      t.bigint :origen_id, null: false
      t.references :detalle_asiento_origen, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: { name: 'idx_tarjeta_detalle_origen' }
      t.references :cuenta_bancaria, null: false, foreign_key: { to_table: :cuentas_bancarias }
      %i[puente banco comision].each do |rol|
        t.references "cuenta_contable_#{rol}", null: rol == :comision, foreign_key: { to_table: :cuentas_contables }, index: { name: "idx_tarjeta_cuenta_#{rol}" }
      end
      t.references :divisa, null: false, foreign_key: true
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.integer :revision, null: false
      t.date :fecha_efectiva, null: false
      t.decimal :bruto, :comision, :neto, precision: 18, scale: 2, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.text :evidencia, null: false
      t.timestamps
    end
    add_index :liquidaciones_tarjetas, :request_key, unique: true
    add_index :liquidaciones_tarjetas, [:detalle_asiento_origen_id, :revision], unique: true, name: 'idx_tarjeta_origen_revision'
    add_check_constraint :liquidaciones_tarjetas, "revision > 0 AND bruto > 0 AND comision >= 0 AND neto > 0 AND bruto = comision + neto AND origen_type IN ('CabeceraFactura', 'RecibosIngreso')", name: 'chk_tarjeta_importes'
    create_table :reversiones_liquidaciones_tarjetas do |t|
      t.references :liquidacion_tarjeta, null: false, foreign_key: { to_table: :liquidaciones_tarjetas }, index: { unique: true }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.date :fecha_efectiva, null: false
      t.text :motivo, :evidencia, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.timestamps
    end
    add_index :reversiones_liquidaciones_tarjetas, :request_key, unique: true, name: 'idx_reversa_tarjeta_key'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_liquidacion_tarjeta() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'La evidencia de liquidación de tarjeta es inmutable';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER liquidacion_tarjeta_inmutable BEFORE UPDATE OR DELETE ON liquidaciones_tarjetas
      FOR EACH ROW EXECUTE FUNCTION proteger_liquidacion_tarjeta();
      CREATE TRIGGER reversion_liquidacion_tarjeta_inmutable BEFORE UPDATE OR DELETE ON reversiones_liquidaciones_tarjetas
      FOR EACH ROW EXECUTE FUNCTION proteger_liquidacion_tarjeta();
    SQL
  end

  def down
    execute 'DROP TRIGGER IF EXISTS reversion_liquidacion_tarjeta_inmutable ON reversiones_liquidaciones_tarjetas'
    execute 'DROP TRIGGER IF EXISTS liquidacion_tarjeta_inmutable ON liquidaciones_tarjetas'
    execute 'DROP FUNCTION IF EXISTS proteger_liquidacion_tarjeta()'
    drop_table :reversiones_liquidaciones_tarjetas
    drop_table :liquidaciones_tarjetas
  end
end
