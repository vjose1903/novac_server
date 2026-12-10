class CreateDetallesNotasCreditoCompras < ActiveRecord::Migration[7.2]
  def change
    add_column :notas_credito_compras, :tasa_documento_suplidor_snapshot, :decimal, precision: 20, scale: 10

    create_table :detalles_notas_credito_compras do |t|
      t.references :nota_credito_compra, null: false,
        foreign_key: { to_table: :notas_credito_compras, on_delete: :restrict },
        index: { name: 'idx_det_ncc_nota' }
      t.references :detalle_factura, null: false,
        foreign_key: { on_delete: :restrict }, index: { name: 'idx_det_ncc_factura_linea' }
      t.references :movimiento_inventario_valorizado,
        foreign_key: { to_table: :movimientos_inventario_valorizados, on_delete: :restrict },
        index: { name: 'idx_det_ncc_wac_fuente' }

      t.string :naturaleza, limit: 24, null: false
      t.string :codigo_origen_snapshot, limit: 100
      t.string :descripcion_origen_snapshot, limit: 500, null: false
      t.string :unidad_origen_snapshot, limit: 100, null: false

      t.decimal :cantidad_documento, precision: 30, scale: 12
      t.decimal :cantidad_base, precision: 30, scale: 12
      t.decimal :cantidad_origen_snapshot, precision: 30, scale: 12, null: false
      t.decimal :cantidad_base_origen_snapshot, precision: 30, scale: 12, null: false

      t.decimal :importe_base_origen_snapshot, precision: 20, scale: 6, null: false
      t.decimal :importe_descuento_origen_snapshot, precision: 20, scale: 6, null: false
      t.decimal :importe_itbis_origen_snapshot, precision: 20, scale: 6, null: false
      t.decimal :importe_total_origen_snapshot, precision: 20, scale: 6, null: false
      t.decimal :importe_total_funcional_origen_snapshot, precision: 20, scale: 6, null: false
      t.decimal :importe_itbis_funcional_origen_snapshot, precision: 20, scale: 6, null: false
      t.decimal :importe_descuento_funcional_origen_snapshot, precision: 20, scale: 6, null: false
      t.boolean :calcular_itbis_snapshot

      t.decimal :importe_base, precision: 20, scale: 6, null: false
      t.decimal :importe_descuento, precision: 20, scale: 6, null: false
      t.decimal :importe_itbis, precision: 20, scale: 6, null: false
      t.decimal :importe_otros, precision: 20, scale: 6, null: false
      t.decimal :importe_total, precision: 20, scale: 6, null: false
      t.string :divisa_codigo_snapshot, limit: 30, null: false
      t.decimal :tasa_factura_snapshot, precision: 20, scale: 10, null: false

      t.decimal :cantidad_wac_origen_snapshot, precision: 30, scale: 12
      t.decimal :costo_unitario_wac_funcional_snapshot, precision: 20, scale: 10
      t.decimal :valor_wac_funcional_snapshot, precision: 20, scale: 6
      t.timestamps
    end

    add_index :detalles_notas_credito_compras,
      %i[nota_credito_compra_id detalle_factura_id], unique: true,
      name: 'idx_det_ncc_nota_linea_unica'
    add_check_constraint :detalles_notas_credito_compras,
      "naturaleza IN ('devolucion_fisica', 'ajuste_no_fisico') AND " \
      "importe_base > 0 AND importe_descuento >= 0 AND importe_itbis >= 0 AND " \
      "importe_otros >= 0 AND importe_total > 0 AND " \
      "importe_descuento <= importe_base AND " \
      "importe_total = importe_base - importe_descuento + importe_itbis + importe_otros AND " \
      "((naturaleza = 'devolucion_fisica' AND cantidad_documento > 0 AND cantidad_base > 0) OR " \
      "(naturaleza = 'ajuste_no_fisico' AND cantidad_documento IS NULL AND cantidad_base IS NULL)) AND " \
      "cantidad_origen_snapshot > 0 AND cantidad_base_origen_snapshot > 0 AND " \
      "importe_base_origen_snapshot > 0 AND importe_descuento_origen_snapshot >= 0 AND " \
      "importe_itbis_origen_snapshot >= 0 AND importe_total_origen_snapshot > 0 AND " \
      "importe_total_funcional_origen_snapshot > 0 AND importe_itbis_funcional_origen_snapshot >= 0 AND " \
      "importe_descuento_funcional_origen_snapshot >= 0 AND " \
      "tasa_factura_snapshot > 0 AND length(trim(divisa_codigo_snapshot)) > 0",
      name: 'detalle_ncc_snapshot_valido'
  end
end
