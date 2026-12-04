class LinkCashFlowRulesToPolicies < ActiveRecord::Migration[7.2]
  def up
    add_column :reglas_flujo_efectivo, :politica_key, :string, limit: 60, null: true
    add_check_constraint :reglas_flujo_efectivo,
      "politica_key IS NULL OR (selector_tipo IN ('evento', 'manual') AND politica_key IN ('intereses_recibidos', 'intereses_pagados', 'dividendos_recibidos', 'dividendos_pagados'))",
      name: 'regla_flujo_politica_key_valida'
    add_index :reglas_flujo_efectivo, %i[configuracion_flujo_efectivo_id politica_key],
      where: 'politica_key IS NOT NULL', name: 'idx_reglas_flujo_politica_key'
  end

  def down
    if select_value('SELECT 1 FROM reglas_flujo_efectivo WHERE politica_key IS NOT NULL LIMIT 1')
      raise ActiveRecord::IrreversibleMigration, 'Las políticas asociadas a reglas están en snapshots publicados; publique una nueva versión sin asociaciones antes de revertir.'
    end

    remove_index :reglas_flujo_efectivo, name: 'idx_reglas_flujo_politica_key'
    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_politica_key_valida'
    remove_column :reglas_flujo_efectivo, :politica_key
  end
end
