class ExpandCashFlowRuleActivities < ActiveRecord::Migration[7.2]
  def up
    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_efectivo_campos_validos'
    add_check_constraint :reglas_flujo_efectivo, <<~SQL.squish,
      actividad IN ('operacion', 'inversion', 'financiamiento', 'transferencia_interna') AND
      length(trim(rubro)) > 0 AND orden > 0 AND
      (ajuste_indirecto IS NULL OR ajuste_indirecto IN ('mantener_signo', 'invertir_signo', 'sin_ajuste')) AND
      ((selector_tipo = 'evento' AND ajuste_indirecto IS NULL) OR
       (selector_tipo = 'cuenta_contable' AND actividad = 'operacion' AND ajuste_indirecto IS NOT NULL)) AND
      (actividad <> 'transferencia_interna' OR selector_tipo = 'evento')
      SQL
      name: 'regla_flujo_efectivo_campos_validos'
  end

  def down
    if select_value("SELECT 1 FROM reglas_flujo_efectivo WHERE actividad = 'transferencia_interna' LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, 'No se puede revertir esta migración mientras existan reglas de transferencia_interna; reclasifique o retire esas reglas mediante una nueva configuración aprobada antes de continuar.'
    end

    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_efectivo_campos_validos'
    add_check_constraint :reglas_flujo_efectivo,
      "actividad IN ('operacion', 'inversion', 'financiamiento') AND length(trim(rubro)) > 0 AND orden > 0 AND (ajuste_indirecto IS NULL OR ajuste_indirecto IN ('mantener_signo', 'invertir_signo', 'sin_ajuste'))",
      name: 'regla_flujo_efectivo_campos_validos'
  end
end
