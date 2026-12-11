class AddFxDepositSettlementPolicyAndSnapshots < ActiveRecord::Migration[7.1]
  def change
    add_column :depositos, :es_moneda_funcional_snapshot, :boolean
    add_column :depositos, :divisa_codigo_snapshot, :string
    add_column :origenes_configuracion_liquidaciones_depositos, :fuente_tasa_fx, :string
    add_column :origenes_configuracion_liquidaciones_depositos, :tratamiento_valor_origen_fx, :string
    add_reference :origenes_configuracion_liquidaciones_depositos, :cuenta_ganancia_realizada_fx,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
    add_reference :origenes_configuracion_liquidaciones_depositos, :cuenta_perdida_realizada_fx,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
    add_column :liquidaciones_depositos, :snapshot_monetario, :jsonb, null: false, default: {}
    add_column :reversiones_liquidaciones_depositos, :snapshot_monetario, :jsonb, null: false, default: {}
    add_check_constraint :origenes_configuracion_liquidaciones_depositos,
      "(fuente_tasa_fx IS NULL AND tratamiento_valor_origen_fx IS NULL AND cuenta_ganancia_realizada_fx_id IS NULL AND cuenta_perdida_realizada_fx_id IS NULL) OR (fuente_tasa_fx IN ('snapshot_deposito', 'tasa_cambio_por_fecha', 'captura_manual') AND tratamiento_valor_origen_fx IN ('conservar_valor_libros', 'reexpresar_a_tasa_liquidacion') AND cuenta_ganancia_realizada_fx_id IS NOT NULL AND cuenta_perdida_realizada_fx_id IS NOT NULL AND cuenta_ganancia_realizada_fx_id <> cuenta_perdida_realizada_fx_id)",
      name: 'chk_origen_config_liq_deposito_fx_policy'
  end
end
