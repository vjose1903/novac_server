class AddIndirectCashFlowAdjustmentContract < ActiveRecord::Migration[7.2]
  def up
    add_column :politicas_flujo_efectivo, :tratamiento_base, :string, limit: 40
    add_column :politicas_flujo_efectivo, :sin_cuenta_devengada, :boolean
    add_column :politicas_flujo_efectivo, :confirma_sin_impacto_resultado, :boolean
    add_column :reglas_flujo_efectivo, :clase_ajuste, :string, limit: 40
    add_column :reglas_flujo_efectivo, :cuenta_dedicada, :boolean
    add_column :reglas_flujo_efectivo, :actividad_destino, :string, limit: 20

    add_check_constraint :politicas_flujo_efectivo,
      "tratamiento_base IS NULL OR tratamiento_base IN ('incluido_en_resultado', 'no_incluido_en_resultado')",
      name: 'politica_flujo_tratamiento_base_valido'
    add_check_constraint :politicas_flujo_efectivo,
      "politica IN ('intereses_recibidos', 'intereses_pagados', 'dividendos_recibidos', 'dividendos_pagados') OR (tratamiento_base IS NULL AND sin_cuenta_devengada IS NULL)",
      name: 'politica_flujo_base_solo_intereses_dividendos'
    add_check_constraint :politicas_flujo_efectivo,
      "(politica IN ('intereses_recibidos', 'intereses_pagados', 'dividendos_recibidos', 'dividendos_pagados') AND ((tratamiento_base IS NULL AND confirma_sin_impacto_resultado IS NULL) OR (tratamiento_base IS NOT NULL AND (tratamiento_base = 'no_incluido_en_resultado' OR confirma_sin_impacto_resultado IS NULL)))) OR (politica NOT IN ('intereses_recibidos', 'intereses_pagados', 'dividendos_recibidos', 'dividendos_pagados') AND confirma_sin_impacto_resultado IS NULL)",
      name: 'politica_flujo_confirma_sin_impacto_consistente'
    add_check_constraint :reglas_flujo_efectivo,
      "clase_ajuste IS NULL OR (selector_tipo = 'cuenta_contable' AND clase_ajuste IN ('capital_trabajo', 'partida_no_monetaria', 'reclasificacion_politica', 'saldo_devengado_politica', 'reclasificacion_no_operativa', 'sin_ajuste'))",
      name: 'regla_flujo_clase_ajuste_valida'
    add_check_constraint :reglas_flujo_efectivo,
      "(clase_ajuste IN ('partida_no_monetaria', 'reclasificacion_politica', 'saldo_devengado_politica', 'reclasificacion_no_operativa') AND cuenta_dedicada IS TRUE) OR (clase_ajuste NOT IN ('partida_no_monetaria', 'reclasificacion_politica', 'saldo_devengado_politica', 'reclasificacion_no_operativa') AND cuenta_dedicada IS NULL) OR (clase_ajuste IS NULL AND cuenta_dedicada IS NULL)",
      name: 'regla_flujo_cuenta_dedicada_consistente'
    add_check_constraint :reglas_flujo_efectivo,
      "(clase_ajuste = 'reclasificacion_no_operativa' AND actividad_destino IS NOT NULL AND actividad_destino IN ('inversion', 'financiamiento') AND cuenta_dedicada IS TRUE AND politica_key IS NULL AND ajuste_indirecto IS NULL) OR (clase_ajuste IS DISTINCT FROM 'reclasificacion_no_operativa' AND actividad_destino IS NULL)",
      name: 'regla_flujo_actividad_destino_consistente'

    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_politica_key_valida'
    add_check_constraint :reglas_flujo_efectivo, <<~SQL.squish,
      politica_key IS NULL OR
      (politica_key IN ('intereses_recibidos', 'intereses_pagados', 'dividendos_recibidos', 'dividendos_pagados') AND (
        selector_tipo IN ('evento', 'manual') OR
        (selector_tipo = 'cuenta_contable' AND clase_ajuste IN ('reclasificacion_politica', 'saldo_devengado_politica'))
      ))
      SQL
      name: 'regla_flujo_politica_key_valida'
    add_check_constraint :reglas_flujo_efectivo,
      "(clase_ajuste IN ('reclasificacion_politica', 'saldo_devengado_politica') AND politica_key IS NOT NULL) OR (clase_ajuste NOT IN ('reclasificacion_politica', 'saldo_devengado_politica') AND politica_key IS NULL) OR clase_ajuste IS NULL",
      name: 'regla_flujo_clase_politica_consistente'
  end

  def down
    if select_value(<<~SQL.squish)
      SELECT 1 FROM reglas_flujo_efectivo
      WHERE clase_ajuste IS NOT NULL OR cuenta_dedicada IS NOT NULL OR actividad_destino IS NOT NULL
        OR (selector_tipo = 'cuenta_contable' AND politica_key IS NOT NULL)
      LIMIT 1
    SQL
      raise ActiveRecord::IrreversibleMigration, 'Las reglas de ajuste indirecto publicadas no se pueden retirar sin perder clasificación; publique una nueva versión y diseñe una migración de reversa explícita.'
    end
    if select_value("SELECT 1 FROM politicas_flujo_efectivo WHERE tratamiento_base IS NOT NULL OR sin_cuenta_devengada IS NOT NULL OR confirma_sin_impacto_resultado IS NOT NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, 'Los tratamientos de políticas EFE ya están publicados; no se pueden revertir sin perder configuración.'
    end

    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_cuenta_dedicada_consistente'
    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_actividad_destino_consistente'
    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_clase_politica_consistente'
    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_politica_key_valida'
    add_check_constraint :reglas_flujo_efectivo,
      "politica_key IS NULL OR (selector_tipo IN ('evento', 'manual') AND politica_key IN ('intereses_recibidos', 'intereses_pagados', 'dividendos_recibidos', 'dividendos_pagados'))",
      name: 'regla_flujo_politica_key_valida'
    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_clase_ajuste_valida'
    remove_check_constraint :politicas_flujo_efectivo, name: 'politica_flujo_base_solo_intereses_dividendos'
    remove_check_constraint :politicas_flujo_efectivo, name: 'politica_flujo_confirma_sin_impacto_consistente'
    remove_check_constraint :politicas_flujo_efectivo, name: 'politica_flujo_tratamiento_base_valido'
    remove_column :reglas_flujo_efectivo, :clase_ajuste
    remove_column :reglas_flujo_efectivo, :cuenta_dedicada
    remove_column :reglas_flujo_efectivo, :actividad_destino
    remove_column :politicas_flujo_efectivo, :sin_cuenta_devengada
    remove_column :politicas_flujo_efectivo, :confirma_sin_impacto_resultado
    remove_column :politicas_flujo_efectivo, :tratamiento_base
  end
end
