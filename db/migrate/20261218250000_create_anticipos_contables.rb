class CreateAnticiposContables < ActiveRecord::Migration[7.2]
  def up
    create_table :anticipos_contables do |t|
      t.string :tipo, :tercero_type, :codigo_divisa, :request_key, :request_fingerprint, null: false
      t.bigint :tercero_id, null: false
      t.references :divisa, null: false, foreign_key: true
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      %i[anticipo efectivo].each do |rol|
        t.references "cuenta_contable_#{rol}", null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: "idx_anticipo_cuenta_#{rol}" }
      end
      t.date :fecha_efectiva, null: false
      t.decimal :monto, precision: 18, scale: 2, null: false
      t.text :evidencia, null: false
      t.timestamps
    end
    add_index :anticipos_contables, :request_key, unique: true, name: 'idx_anticipo_request'
    add_check_constraint :anticipos_contables, "monto > 0 AND ((tipo = 'cliente' AND tercero_type = 'Cliente') OR (tipo = 'suplidor' AND tercero_type = 'Suplidor'))", name: 'chk_anticipo_tipo_monto'
    create_table :aplicaciones_anticipos_contables do |t|
      t.references :anticipo_contable, null: false, foreign_key: { to_table: :anticipos_contables }
      t.references :cabecera_factura, null: false, foreign_key: true
      t.references :detalle_asiento_factura, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: { name: 'idx_aplicacion_anticipo_gl' }
      t.references :cuenta_contable_documento, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_aplicacion_anticipo_cuenta' }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.date :fecha_efectiva, null: false
      t.decimal :monto, precision: 18, scale: 2, null: false
      t.decimal :saldo_documento_anterior, :saldo_documento_posterior, precision: 18, scale: 2, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.text :evidencia, null: false
      t.timestamps
    end
    add_index :aplicaciones_anticipos_contables, :request_key, unique: true, name: 'idx_aplicacion_anticipo_request'
    add_check_constraint :aplicaciones_anticipos_contables, 'monto > 0', name: 'chk_aplicacion_anticipo_monto'
    create_table :devoluciones_anticipos_contables do |t|
      t.references :anticipo_contable, null: false, foreign_key: { to_table: :anticipos_contables }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.date :fecha_efectiva, null: false
      t.decimal :monto, precision: 18, scale: 2, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.text :evidencia, null: false
      t.timestamps
    end
    add_index :devoluciones_anticipos_contables, :request_key, unique: true, name: 'idx_devolucion_anticipo_request'
    add_check_constraint :devoluciones_anticipos_contables, 'monto > 0', name: 'chk_devolucion_anticipo_monto'
    create_table :reversiones_anticipos_contables do |t|
      t.references :anticipo_contable, null: false, foreign_key: { to_table: :anticipos_contables }
      t.references :aplicacion_anticipo_contable, foreign_key: { to_table: :aplicaciones_anticipos_contables }, index: { unique: true, name: 'idx_reversion_anticipo_aplicacion' }
      t.references :devolucion_anticipo_contable, foreign_key: { to_table: :devoluciones_anticipos_contables }, index: { unique: true, name: 'idx_reversion_anticipo_devolucion' }
      t.boolean :revierte_origen, null: false, default: false
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.date :fecha_efectiva, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.text :motivo, :evidencia, null: false
      t.timestamps
    end
    add_index :reversiones_anticipos_contables, :request_key, unique: true, name: 'idx_reversion_anticipo_request'
    add_index :reversiones_anticipos_contables, :anticipo_contable_id, unique: true, where: 'revierte_origen', name: 'idx_reversion_anticipo_origen'
    add_check_constraint :reversiones_anticipos_contables, '(CASE WHEN revierte_origen THEN 1 ELSE 0 END) + (CASE WHEN aplicacion_anticipo_contable_id IS NOT NULL THEN 1 ELSE 0 END) + (CASE WHEN devolucion_anticipo_contable_id IS NOT NULL THEN 1 ELSE 0 END) = 1', name: 'chk_reversion_anticipo_destino'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_anticipo_contable() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'Los anticipos contables y sus movimientos son inmutables';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER anticipo_contable_inmutable BEFORE UPDATE OR DELETE ON anticipos_contables
      FOR EACH ROW EXECUTE FUNCTION proteger_anticipo_contable();
      CREATE TRIGGER aplicacion_anticipo_contable_inmutable BEFORE UPDATE OR DELETE ON aplicaciones_anticipos_contables
      FOR EACH ROW EXECUTE FUNCTION proteger_anticipo_contable();
      CREATE TRIGGER devolucion_anticipo_contable_inmutable BEFORE UPDATE OR DELETE ON devoluciones_anticipos_contables
      FOR EACH ROW EXECUTE FUNCTION proteger_anticipo_contable();
      CREATE TRIGGER reversion_anticipo_contable_inmutable BEFORE UPDATE OR DELETE ON reversiones_anticipos_contables
      FOR EACH ROW EXECUTE FUNCTION proteger_anticipo_contable();
    SQL
  end

  def down
    drop_table :reversiones_anticipos_contables
    drop_table :devoluciones_anticipos_contables
    drop_table :aplicaciones_anticipos_contables
    drop_table :anticipos_contables
    execute 'DROP FUNCTION IF EXISTS proteger_anticipo_contable()'
  end
end
