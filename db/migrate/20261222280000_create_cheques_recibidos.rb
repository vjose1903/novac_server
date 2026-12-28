class CreateChequesRecibidos < ActiveRecord::Migration[7.2]
  def up
    create_table :configuraciones_cheques_recibidos do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :motivo, null: false, limit: 500
      t.references :cuenta_transitoria, null: false, foreign_key: { to_table: :cuentas_contables }
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end
    add_index :configuraciones_cheques_recibidos, :version, unique: true
    add_index :configuraciones_cheques_recibidos, :vigente_desde, unique: true
    create_table :cheques_recibidos do |t|
      t.references :configuracion_cheques_recibidos, null: false,
        foreign_key: { to_table: :configuraciones_cheques_recibidos }, index: { name: 'idx_cheque_recibido_config' }
      t.references :recibos_ingreso, null: false, foreign_key: { to_table: :recibos_ingresos }, index: false
      t.bigint :metodo_de_pago_id, null: false
      t.references :detalle_asiento_contable, null: false, foreign_key: { to_table: :detalles_asientos_contables }
      t.references :cuenta_transitoria, null: false, foreign_key: { to_table: :cuentas_contables }
      t.references :user, null: false, foreign_key: true
      t.references :divisa, null: false, foreign_key: true
      t.string :divisa_codigo_snapshot, null: false
      t.string :numero, null: false, limit: 100
      t.string :banco, null: false, limit: 200
      t.date :fecha_cheque, null: false
      t.decimal :monto, precision: 20, scale: 6, null: false
      t.timestamps
    end
    add_index :cheques_recibidos, :recibos_ingreso_id, unique: true
    add_index :cheques_recibidos, :metodo_de_pago_id, unique: true
    add_index :cheques_recibidos, :detalle_asiento_contable_id, unique: true, name: 'idx_cheque_recibido_gl_unico'
    add_index :cheques_recibidos, 'lower(banco), lower(numero), fecha_cheque', unique: true, name: 'idx_cheque_recibido_identidad'
    add_foreign_key :cheques_recibidos, :metodo_de_pago, column: :metodo_de_pago_id
    add_reference :liquidaciones_depositos, :cheque_recibido, foreign_key: { to_table: :cheques_recibidos }, index: { unique: true }
    remove_check_constraint :liquidaciones_depositos, name: 'liquidacion_deposito_fuente_recibo_coherente'
    add_check_constraint :liquidaciones_depositos, <<~SQL.squish, name: 'liquidacion_deposito_fuente_recibo_coherente'
      (tipo_origen_snapshot = 'cobro_vinculado' AND recibo_ingreso_id IS NOT NULL AND
        ((tender_recibo_divisa_id IS NOT NULL AND cheque_recibido_id IS NULL) OR
         (tender_recibo_divisa_id IS NULL AND cheque_recibido_id IS NOT NULL))) OR
      (tipo_origen_snapshot <> 'cobro_vinculado' AND recibo_ingreso_id IS NULL AND tender_recibo_divisa_id IS NULL AND cheque_recibido_id IS NULL)
    SQL
    execute <<~SQL
      CREATE FUNCTION proteger_cheque_recibido_historico() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'La evidencia de cheque recibido es inmutable';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER configuracion_cheque_inmutable BEFORE UPDATE OR DELETE ON configuraciones_cheques_recibidos
        FOR EACH ROW EXECUTE FUNCTION proteger_cheque_recibido_historico();
      CREATE TRIGGER cheque_recibido_inmutable BEFORE UPDATE OR DELETE ON cheques_recibidos
        FOR EACH ROW EXECUTE FUNCTION proteger_cheque_recibido_historico();
    SQL
  end

  def down
    execute 'DROP TRIGGER cheque_recibido_inmutable ON cheques_recibidos'
    execute 'DROP TRIGGER configuracion_cheque_inmutable ON configuraciones_cheques_recibidos'
    execute 'DROP FUNCTION proteger_cheque_recibido_historico()'
    remove_check_constraint :liquidaciones_depositos, name: 'liquidacion_deposito_fuente_recibo_coherente'
    add_check_constraint :liquidaciones_depositos,
      "(tipo_origen_snapshot = 'cobro_vinculado' AND recibo_ingreso_id IS NOT NULL AND tender_recibo_divisa_id IS NOT NULL) OR (tipo_origen_snapshot <> 'cobro_vinculado' AND recibo_ingreso_id IS NULL AND tender_recibo_divisa_id IS NULL)",
      name: 'liquidacion_deposito_fuente_recibo_coherente'
    remove_reference :liquidaciones_depositos, :cheque_recibido, foreign_key: true
    drop_table :cheques_recibidos
    drop_table :configuraciones_cheques_recibidos
  end
end
