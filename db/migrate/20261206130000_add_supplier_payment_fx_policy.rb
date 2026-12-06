class AddSupplierPaymentFxPolicy < ActiveRecord::Migration[7.2]
  def up
    remove_check_constraint :politicas_monedas_extranjeras, name: 'politica_moneda_extranjera_valida'
    add_check_constraint :politicas_monedas_extranjeras,
      "evento_key IN ('factura_venta', 'recibo_ingreso', 'pago_suplidor_fx') AND fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual') AND ((evento_key = 'factura_venta' AND cuenta_ganancia_realizada_id IS NULL AND cuenta_perdida_realizada_id IS NULL) OR (evento_key IN ('recibo_ingreso', 'pago_suplidor_fx') AND cuenta_ganancia_realizada_id IS NOT NULL AND cuenta_perdida_realizada_id IS NOT NULL AND cuenta_ganancia_realizada_id <> cuenta_perdida_realizada_id))",
      name: 'politica_moneda_extranjera_valida'
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'No se elimina la política FX de pagos a suplidores porque versiones publicadas pueden referenciarla.'
  end
end
