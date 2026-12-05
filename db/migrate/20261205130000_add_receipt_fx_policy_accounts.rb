class AddReceiptFxPolicyAccounts < ActiveRecord::Migration[7.2]
  def up
    add_reference :politicas_monedas_extranjeras, :cuenta_ganancia_realizada,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
    add_reference :politicas_monedas_extranjeras, :cuenta_perdida_realizada,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }

    remove_check_constraint :politicas_monedas_extranjeras, name: 'politica_moneda_extranjera_valida'
    add_check_constraint :politicas_monedas_extranjeras,
      "evento_key IN ('factura_venta', 'recibo_ingreso') AND fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual') AND ((evento_key = 'factura_venta' AND cuenta_ganancia_realizada_id IS NULL AND cuenta_perdida_realizada_id IS NULL) OR (evento_key = 'recibo_ingreso' AND cuenta_ganancia_realizada_id IS NOT NULL AND cuenta_perdida_realizada_id IS NOT NULL AND cuenta_ganancia_realizada_id <> cuenta_perdida_realizada_id))",
      name: 'politica_moneda_extranjera_valida'
  end

  def down
    remove_check_constraint :politicas_monedas_extranjeras, name: 'politica_moneda_extranjera_valida'
    add_check_constraint :politicas_monedas_extranjeras,
      "evento_key = 'factura_venta' AND fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual')",
      name: 'politica_moneda_extranjera_valida'
    remove_reference :politicas_monedas_extranjeras, :cuenta_ganancia_realizada,
      foreign_key: { to_table: :cuentas_contables }
    remove_reference :politicas_monedas_extranjeras, :cuenta_perdida_realizada,
      foreign_key: { to_table: :cuentas_contables }
  end
end
