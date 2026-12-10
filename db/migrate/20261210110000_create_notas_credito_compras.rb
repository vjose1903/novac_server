class CreateNotasCreditoCompras < ActiveRecord::Migration[7.2]
  def change
    create_table :notas_credito_compras do |t|
      t.references :cabecera_factura, null: false, foreign_key: { on_delete: :restrict }
      t.references :suplidor, null: false, foreign_key: { on_delete: :restrict }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :tasa_cambio, null: false, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
      t.string :numero_documento, null: false, limit: 100
      t.string :tipo_documento, null: false, limit: 20
      t.string :divisa_codigo_snapshot, null: false, limit: 30
      t.string :estado, null: false, default: 'pendiente_contabilizar', limit: 40
      t.string :idempotency_key, null: false, limit: 128
      t.string :request_fingerprint, null: false, limit: 64
      t.date :fecha_documento, null: false
      t.date :fecha_equivalente, null: false
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_factura_snapshot, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional_estimado, precision: 20, scale: 6, null: false
      t.text :descripcion
      t.timestamps
    end

    add_index :notas_credito_compras, :idempotency_key, unique: true,
      name: 'idx_notas_credito_compras_idempotencia'
    add_index :notas_credito_compras, %i[suplidor_id numero_documento], unique: true,
      name: 'idx_notas_credito_compras_documento_suplidor'
    add_index :notas_credito_compras, %i[cabecera_factura_id fecha_equivalente],
      name: 'idx_notas_credito_compras_factura_fecha'
    add_check_constraint :notas_credito_compras,
      "tipo_documento IN ('regular', 'electronico') AND estado = 'pendiente_contabilizar' AND importe_divisa > 0 AND tasa_factura_snapshot > 0 AND importe_funcional_estimado > 0 AND length(trim(numero_documento)) > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND length(trim(request_fingerprint)) = 64",
      name: 'nota_credito_compra_snapshot_pendiente_valido'

  end
end
