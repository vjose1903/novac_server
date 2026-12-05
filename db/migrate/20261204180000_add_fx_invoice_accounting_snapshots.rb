class AddFxInvoiceAccountingSnapshots < ActiveRecord::Migration[7.2]
  def change
    add_reference :cabecera_facturas, :configuracion_moneda_extranjera,
      foreign_key: { to_table: :configuraciones_monedas_extranjeras, on_delete: :restrict }
    add_reference :cabecera_facturas, :divisa_funcional,
      foreign_key: { to_table: :divisas, on_delete: :restrict }
    add_column :cabecera_facturas, :configuracion_moneda_extranjera_version, :integer
    add_column :cabecera_facturas, :fuente_tasa_fx, :string, limit: 40
    add_column :cabecera_facturas, :divisa_funcional_codigo_snapshot, :string, limit: 30
    add_column :cabecera_facturas, :total_divisa_decimal, :decimal, precision: 20, scale: 6
    add_column :cabecera_facturas, :itbis_divisa_decimal, :decimal, precision: 20, scale: 6
    add_column :cabecera_facturas, :descuento_divisa_decimal, :decimal, precision: 20, scale: 6
    add_column :cabecera_facturas, :total_funcional_decimal, :decimal, precision: 20, scale: 6
    add_column :cabecera_facturas, :itbis_funcional_decimal, :decimal, precision: 20, scale: 6
    add_column :cabecera_facturas, :descuento_funcional_decimal, :decimal, precision: 20, scale: 6
    add_column :cabecera_facturas, :total_funcional_redondeo_decimal, :decimal, precision: 20, scale: 6
    add_column :cabecera_facturas, :itbis_funcional_redondeo_decimal, :decimal, precision: 20, scale: 6
    add_column :cabecera_facturas, :descuento_funcional_redondeo_decimal, :decimal, precision: 20, scale: 6

    add_column :detalle_facturas, :total_divisa_decimal, :decimal, precision: 20, scale: 6
    add_column :detalle_facturas, :itbis_divisa_decimal, :decimal, precision: 20, scale: 6
    add_column :detalle_facturas, :descuento_divisa_decimal, :decimal, precision: 20, scale: 6
    add_column :detalle_facturas, :total_funcional_decimal, :decimal, precision: 20, scale: 6
    add_column :detalle_facturas, :itbis_funcional_decimal, :decimal, precision: 20, scale: 6
    add_column :detalle_facturas, :descuento_funcional_decimal, :decimal, precision: 20, scale: 6

    add_column :partidas_cuentas_cobrar_divisas, :revision, :integer, null: false, default: 1
    add_index :partidas_cuentas_cobrar_divisas,
      %i[cabecera_factura_id evento revision], unique: true,
      name: 'idx_partida_cxc_factura_evento_revision'

    add_check_constraint :cabecera_facturas,
      "(configuracion_moneda_extranjera_id IS NULL) = (configuracion_moneda_extranjera_version IS NULL) AND (divisa_funcional_id IS NULL) = (divisa_funcional_codigo_snapshot IS NULL) AND (total_divisa_decimal IS NULL OR total_divisa_decimal >= 0) AND (total_funcional_decimal IS NULL OR total_funcional_decimal >= 0)",
      name: 'cabecera_factura_snapshot_fx_consistente'
    add_check_constraint :detalle_facturas,
      "(total_divisa_decimal IS NULL OR total_divisa_decimal >= 0) AND (total_funcional_decimal IS NULL OR total_funcional_decimal >= 0)",
      name: 'detalle_factura_snapshot_fx_consistente'
    add_check_constraint :partidas_cuentas_cobrar_divisas,
      'revision > 0',
      name: 'partida_cxc_divisa_revision_positiva'
    add_column :evidencias_moneda_detalles_asientos, :ajuste_redondeo_funcional,
      :decimal, precision: 20, scale: 6, null: false, default: 0
    add_check_constraint :evidencias_moneda_detalles_asientos,
      "fuente_tasa = 'tasa_documento' OR ajuste_redondeo_funcional = 0",
      name: 'evidencia_moneda_ajuste_documental'
  end
end
