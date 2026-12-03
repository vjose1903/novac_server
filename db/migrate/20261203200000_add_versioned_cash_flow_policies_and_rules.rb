class AddVersionedCashFlowPoliciesAndRules < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_flujos_efectivos, :metodo, :string
    add_check_constraint :configuraciones_flujos_efectivos,
      "metodo IS NULL OR metodo IN ('directo', 'indirecto')",
      name: 'config_flujo_efectivo_metodo_valido'

    create_table :politicas_flujo_efectivo do |t|
      t.references :configuracion_flujo_efectivo, null: false,
        foreign_key: { to_table: :configuraciones_flujos_efectivos, on_delete: :restrict }
      t.string :politica, null: false, limit: 60
      t.string :opcion, null: false, limit: 60
      t.string :etiqueta, limit: 100
      t.references :cuenta_contable, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.timestamps
    end
    add_index :politicas_flujo_efectivo, [:configuracion_flujo_efectivo_id, :politica], unique: true,
      name: 'idx_politicas_flujo_efectivo_unicas'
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
    add_check_constraint :politicas_flujo_efectivo,
      "politica = 'base_ajuste_indirecto' AND opcion = 'otro_resultado' AND length(trim(COALESCE(etiqueta, ''))) > 0 AND cuenta_contable_id IS NOT NULL OR NOT (politica = 'base_ajuste_indirecto' AND opcion = 'otro_resultado')",
      name: 'politica_base_otro_resultado_etiquetada'

    create_table :reglas_flujo_efectivo do |t|
      t.references :configuracion_flujo_efectivo, null: false,
        foreign_key: { to_table: :configuraciones_flujos_efectivos, on_delete: :restrict }
      t.string :selector_tipo, null: false, limit: 30
      t.string :fuente, limit: 120
      t.string :evento, limit: 100
      t.string :rol, limit: 100
      t.references :cuenta_contable, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.string :actividad, null: false, limit: 30
      t.string :rubro, null: false, limit: 100
      t.integer :orden, null: false
      t.string :ajuste_indirecto, limit: 30
      t.timestamps
    end
    add_check_constraint :reglas_flujo_efectivo,
      "(selector_tipo = 'evento' AND cuenta_contable_id IS NULL AND length(trim(COALESCE(fuente, ''))) > 0 AND length(trim(COALESCE(evento, ''))) > 0 AND length(trim(COALESCE(rol, ''))) > 0) OR (selector_tipo = 'cuenta_contable' AND cuenta_contable_id IS NOT NULL AND fuente IS NULL AND evento IS NULL AND rol IS NULL)",
      name: 'regla_flujo_efectivo_selector_exacto'
    add_check_constraint :reglas_flujo_efectivo,
      "actividad IN ('operacion', 'inversion', 'financiamiento') AND length(trim(rubro)) > 0 AND orden > 0 AND (ajuste_indirecto IS NULL OR ajuste_indirecto IN ('mantener_signo', 'invertir_signo', 'sin_ajuste'))",
      name: 'regla_flujo_efectivo_campos_validos'
    add_index :reglas_flujo_efectivo,
      [:configuracion_flujo_efectivo_id, :fuente, :evento, :rol], unique: true,
      where: "selector_tipo = 'evento'", name: 'idx_regla_flujo_evento_selector_unico'
    add_index :reglas_flujo_efectivo,
      [:configuracion_flujo_efectivo_id, :cuenta_contable_id], unique: true,
      where: "selector_tipo = 'cuenta_contable'", name: 'idx_regla_flujo_cuenta_selector_unico'
    add_index :reglas_flujo_efectivo, [:configuracion_flujo_efectivo_id, :orden], unique: true,
      name: 'idx_regla_flujo_orden_unico'
  end
end
