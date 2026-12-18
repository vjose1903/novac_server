class CreateAplicacionesNotasCreditoCompraLocales < ActiveRecord::Migration[7.2]
  def up
    # Una factura en moneda funcional usa tasa 1 sin fila de tasa de cambio.
    change_column_null :notas_credito_compras, :tasa_cambio_id, true
    create_table :aplicaciones_notas_credito_compra_locales do |t|
      t.references :nota_credito_compra, null: false, foreign_key: { to_table: :notas_credito_compras }, index: { unique: true, name: 'idx_aplicacion_nc_compra_local_nota' }
      t.references :cabecera_factura, null: false, foreign_key: true
      t.references :detalle_asiento_cxp, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: { name: 'idx_aplicacion_nc_compra_cxp' }
      t.references :contabilizacion_automatica, null: false, foreign_key: { to_table: :contabilizaciones_automaticas }, index: { name: 'idx_aplicacion_nc_compra_posting' }
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.date :fecha_efectiva, null: false
      t.decimal :monto, :saldo_anterior, :saldo_posterior, precision: 20, scale: 6, null: false
      t.timestamps
    end
    add_check_constraint :aplicaciones_notas_credito_compra_locales, 'monto > 0 AND saldo_anterior - monto = saldo_posterior AND saldo_posterior >= 0', name: 'chk_aplicacion_nc_compra_local'
    execute <<~SQL
      CREATE OR REPLACE FUNCTION proteger_aplicacion_nc_compra_local() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'La aplicación local de nota de compra es inmutable';
      END;
      $$ LANGUAGE plpgsql;
      CREATE TRIGGER aplicacion_nc_compra_local_inmutable BEFORE UPDATE OR DELETE ON aplicaciones_notas_credito_compra_locales
      FOR EACH ROW EXECUTE FUNCTION proteger_aplicacion_nc_compra_local();
    SQL
  end

  def down
    drop_table :aplicaciones_notas_credito_compra_locales
    execute 'DROP FUNCTION IF EXISTS proteger_aplicacion_nc_compra_local()'
    change_column_null :notas_credito_compras, :tasa_cambio_id, false
  end
end
