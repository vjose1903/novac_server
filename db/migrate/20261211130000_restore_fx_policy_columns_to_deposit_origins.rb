class RestoreFxPolicyColumnsToDepositOrigins < ActiveRecord::Migration[7.1]
  TABLE = :origenes_configuracion_liquidaciones_depositos
  POLICY_CHECK = <<~SQL.squish.freeze
    (fuente_tasa_fx IS NULL AND tratamiento_valor_origen_fx IS NULL AND
      cuenta_ganancia_realizada_fx_id IS NULL AND cuenta_perdida_realizada_fx_id IS NULL) OR
    (fuente_tasa_fx IN ('snapshot_deposito', 'tasa_cambio_por_fecha', 'captura_manual') AND
      tratamiento_valor_origen_fx IN ('conservar_valor_libros', 'reexpresar_a_tasa_liquidacion') AND
      cuenta_ganancia_realizada_fx_id IS NOT NULL AND cuenta_perdida_realizada_fx_id IS NOT NULL AND
      cuenta_ganancia_realizada_fx_id <> cuenta_perdida_realizada_fx_id)
  SQL

  def up
    add_column TABLE, :fuente_tasa_fx, :string unless column_exists?(TABLE, :fuente_tasa_fx)
    add_column TABLE, :tratamiento_valor_origen_fx, :string unless column_exists?(TABLE, :tratamiento_valor_origen_fx)
    add_column TABLE, :cuenta_ganancia_realizada_fx_id, :bigint unless column_exists?(TABLE, :cuenta_ganancia_realizada_fx_id)
    add_column TABLE, :cuenta_perdida_realizada_fx_id, :bigint unless column_exists?(TABLE, :cuenta_perdida_realizada_fx_id)

    add_index TABLE, :cuenta_ganancia_realizada_fx_id unless index_exists?(TABLE, :cuenta_ganancia_realizada_fx_id)
    add_index TABLE, :cuenta_perdida_realizada_fx_id unless index_exists?(TABLE, :cuenta_perdida_realizada_fx_id)
    add_foreign_key TABLE, :cuentas_contables, column: :cuenta_ganancia_realizada_fx_id, on_delete: :restrict unless
      foreign_key_exists?(TABLE, :cuentas_contables, column: :cuenta_ganancia_realizada_fx_id)
    add_foreign_key TABLE, :cuentas_contables, column: :cuenta_perdida_realizada_fx_id, on_delete: :restrict unless
      foreign_key_exists?(TABLE, :cuentas_contables, column: :cuenta_perdida_realizada_fx_id)
    add_check_constraint TABLE, POLICY_CHECK, name: 'chk_origen_config_liq_deposito_fx_policy' unless
      check_constraint_exists?(TABLE, name: 'chk_origen_config_liq_deposito_fx_policy')
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'La reparación de columnas de política FX no debe revertir columnas creadas por la migración histórica.'
  end
end
