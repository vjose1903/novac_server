class CreatePurchaseInventoryPostingSources < ActiveRecord::Migration[7.2]
  def change
    create_table :fuentes_asiento_inventario_compras do |t|
      t.references :movimiento_inventario_valorizado, null: false,
        foreign_key: { to_table: :movimientos_inventario_valorizados, on_delete: :restrict }, index: { unique: true }
      t.references :detalle_asiento_contable, null: false,
        foreign_key: { to_table: :detalles_asientos_contables, on_delete: :restrict }, index: { unique: true }
      t.references :contabilizacion_automatica, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.references :cabecera_factura, null: false,
        foreign_key: { to_table: :cabecera_facturas, on_delete: :restrict }
      t.references :detalle_factura, null: false,
        foreign_key: { to_table: :detalle_facturas, on_delete: :restrict }
      t.references :articulo, null: false, foreign_key: { on_delete: :restrict }
      t.references :cuenta_contable_auxiliar, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_contable_control, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :tasa_cambio, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
      t.string :divisa_codigo_snapshot, null: false
      t.decimal :tasa_aplicada_snapshot, precision: 20, scale: 10, null: false
      t.date :tasa_fecha_aplicada_snapshot, null: false
      t.string :itbis_recuperable_snapshot
      t.decimal :itbis_moneda_factura_snapshot, precision: 20, scale: 6, null: false
      t.boolean :itbis_incluido_en_costo_snapshot, null: false
      t.integer :configuracion_costeo_revision_snapshot, null: false
      t.decimal :valor_wac_snapshot, precision: 24, scale: 8, null: false
      t.decimal :valor_funcional_contable_snapshot, precision: 20, scale: 6, null: false
      t.date :fecha_efectiva, null: false
      t.string :plantilla_key, null: false
      t.integer :plantilla_version, null: false
      t.integer :revision, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end

    add_index :fuentes_asiento_inventario_compras, :request_key, unique: true,
      name: 'idx_fuentes_asiento_inv_compra_request'
    add_index :fuentes_asiento_inventario_compras,
      [:cabecera_factura_id, :detalle_factura_id], unique: true,
      name: 'idx_fuentes_asiento_inv_compra_detalle_unico'

    add_check_constraint :fuentes_asiento_inventario_compras,
      "valor_wac_snapshot > 0 AND valor_funcional_contable_snapshot > 0 AND valor_funcional_contable_snapshot = round(valor_wac_snapshot, 6)",
      name: 'fuente_asiento_inv_compra_importes_validos'
    add_check_constraint :fuentes_asiento_inventario_compras,
      "plantilla_key IN ('factura_compra', 'factura_compra_contado_efectivo', 'factura_compra_credito_extranjera') AND plantilla_version > 0 AND revision = 1",
      name: 'fuente_asiento_inv_compra_template_valida'
    add_check_constraint :fuentes_asiento_inventario_compras,
      "(itbis_recuperable_snapshot IS NULL AND itbis_moneda_factura_snapshot = 0 AND itbis_incluido_en_costo_snapshot = FALSE) OR (itbis_recuperable_snapshot IN ('separar_credito_fiscal', 'incluir_en_costo') AND (itbis_moneda_factura_snapshot > 0))",
      name: 'fuente_asiento_inv_compra_itbis_valido'
    add_check_constraint :fuentes_asiento_inventario_compras,
      'configuracion_costeo_revision_snapshot > 0',
      name: 'fuente_asiento_inv_compra_revision_config_valida'
  end
end
