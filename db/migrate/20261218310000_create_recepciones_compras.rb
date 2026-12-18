class CreateRecepcionesCompras < ActiveRecord::Migration[7.2]
  def change
    create_table :recepciones_compras do |t|
      t.references :suplidor, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end
    add_index :recepciones_compras, :request_key, unique: true

    create_table :recepciones_compras_detalles do |t|
      t.references :recepcion_compra, null: false, foreign_key: { to_table: :recepciones_compras }, index: { name: 'idx_recepcion_compra_detalles_recepcion' }
      t.references :articulo, null: false, foreign_key: true
      t.decimal :cantidad_base, precision: 30, scale: 12, null: false
      t.decimal :costo_unitario_funcional, precision: 41, scale: 27, null: false
      t.decimal :valor_funcional, precision: 24, scale: 8, null: false
      t.timestamps
    end
    add_index :recepciones_compras_detalles, [:recepcion_compra_id, :articulo_id], unique: true, name: 'idx_recepcion_compra_articulo'

    create_table :asignaciones_recepciones_compras do |t|
      t.references :recepcion_compra_detalle, null: false, foreign_key: { to_table: :recepciones_compras_detalles }, index: { name: 'idx_asignacion_recepcion_detalle' }
      t.references :detalle_factura, null: false, foreign_key: true, index: { unique: true }
      t.references :detalle_asiento_recepcion, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: { name: 'idx_asignacion_recepcion_asiento' }
      t.references :cuenta_contable_recepcion, null: false, foreign_key: { to_table: :cuentas_contables }, index: { name: 'idx_asignacion_recepcion_cuenta' }
      t.decimal :valor_funcional, precision: 24, scale: 8, null: false
      t.timestamps
    end

    create_table :reversiones_recepciones_compras do |t|
      t.references :recepcion_compra, null: false, foreign_key: { to_table: :recepciones_compras }, index: { unique: true, name: 'idx_rev_recepcion_compra' }
      t.references :user, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end
    add_index :reversiones_recepciones_compras, :request_key, unique: true, name: 'idx_rev_recepcion_request'

    create_table :reversiones_facturas_recepciones_compras do |t|
      t.references :cabecera_factura, null: false, foreign_key: true, index: { unique: true, name: 'idx_rev_factura_recepcion' }
      t.references :user, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end
    add_index :reversiones_facturas_recepciones_compras, :request_key, unique: true, name: 'idx_rev_factura_recepcion_request'
  end
end
