class AddNoForeignCashPolicy < ActiveRecord::Migration[7.2]
  def up
    remove_check_constraint :politicas_flujo_efectivo, name: 'politica_flujo_efectivo_opcion_valida'
    add_check_constraint :politicas_flujo_efectivo, <<~SQL.squish,
      (
        politica = 'transferencias_propias' AND opcion IN ('excluir_del_flujo', 'clasificar_por_regla')
      ) OR (
        politica = 'efectivo_restringido' AND opcion IN ('incluir_con_efectivo', 'presentar_separado', 'excluir_del_efectivo')
      ) OR (
        politica = 'moneda_extranjera' AND opcion IN ('presentar_efecto_separado', 'clasificar_con_flujo_origen', 'bloquear_sin_tipo_cambio', 'sin_saldos_en_moneda_extranjera')
      ) OR (
        politica IN ('intereses_recibidos', 'intereses_pagados', 'dividendos_recibidos', 'dividendos_pagados') AND opcion IN ('operacion', 'inversion', 'financiamiento')
      ) OR (
        politica = 'partidas_no_monetarias' AND opcion IN ('ajustar_en_indirecto', 'excluir_del_estado', 'bloquear_si_falta_ajuste')
      ) OR (
        politica = 'base_ajuste_indirecto' AND opcion IN ('resultado_neto', 'resultado_antes_impuestos', 'resultado_operativo', 'otro_resultado')
      )
      SQL
      name: 'politica_flujo_efectivo_opcion_valida'
  end

  def down
    if select_value("SELECT 1 FROM politicas_flujo_efectivo WHERE politica = 'moneda_extranjera' AND opcion = 'sin_saldos_en_moneda_extranjera' LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, 'Hay snapshots que usan la atestación de ausencia de efectivo en moneda extranjera; publíquelos de nuevo con otra política antes de revertir.'
    end

    remove_check_constraint :politicas_flujo_efectivo, name: 'politica_flujo_efectivo_opcion_valida'
    add_check_constraint :politicas_flujo_efectivo, <<~SQL.squish,
      (
        politica = 'transferencias_propias' AND opcion IN ('excluir_del_flujo', 'clasificar_por_regla')
      ) OR (
        politica = 'efectivo_restringido' AND opcion IN ('incluir_con_efectivo', 'presentar_separado', 'excluir_del_efectivo')
      ) OR (
        politica = 'moneda_extranjera' AND opcion IN ('presentar_efecto_separado', 'clasificar_con_flujo_origen', 'bloquear_sin_tipo_cambio')
      ) OR (
        politica IN ('intereses_recibidos', 'intereses_pagados', 'dividendos_recibidos', 'dividendos_pagados') AND opcion IN ('operacion', 'inversion', 'financiamiento')
      ) OR (
        politica = 'partidas_no_monetarias' AND opcion IN ('ajustar_en_indirecto', 'excluir_del_estado', 'bloquear_si_falta_ajuste')
      ) OR (
        politica = 'base_ajuste_indirecto' AND opcion IN ('resultado_neto', 'resultado_antes_impuestos', 'resultado_operativo', 'otro_resultado')
      )
      SQL
      name: 'politica_flujo_efectivo_opcion_valida'
  end
end
