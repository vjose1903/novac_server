class AddTemplateIdentityToCashFlowRules < ActiveRecord::Migration[7.2]
  def up
    add_column :reglas_flujo_efectivo, :plantilla_key, :string
    add_column :reglas_flujo_efectivo, :plantilla_version, :integer

    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_efectivo_selector_exacto'
    add_check_constraint :reglas_flujo_efectivo, <<~SQL.squish,
      (
        selector_tipo = 'evento' AND cuenta_contable_id IS NULL AND
        length(trim(COALESCE(fuente, ''))) > 0 AND length(trim(COALESCE(evento, ''))) > 0 AND
        length(trim(COALESCE(rol, ''))) > 0 AND
        ((plantilla_key IS NULL AND plantilla_version IS NULL) OR
          (length(trim(plantilla_key)) > 0 AND plantilla_version IS NOT NULL AND plantilla_version > 0))
      ) OR (
        selector_tipo = 'cuenta_contable' AND cuenta_contable_id IS NOT NULL AND
        fuente IS NULL AND evento IS NULL AND rol IS NULL AND plantilla_key IS NULL AND plantilla_version IS NULL
      )
      SQL
      name: 'regla_flujo_efectivo_selector_exacto'

    remove_index :reglas_flujo_efectivo, name: 'idx_regla_flujo_evento_selector_unico'
    add_index :reglas_flujo_efectivo,
      [:configuracion_flujo_efectivo_id, :fuente, :evento, :rol, :plantilla_key, :plantilla_version], unique: true,
      where: "selector_tipo = 'evento' AND plantilla_key IS NOT NULL AND plantilla_version IS NOT NULL",
      name: 'idx_regla_flujo_evento_version_unico'
    add_index :reglas_flujo_efectivo,
      [:configuracion_flujo_efectivo_id, :fuente, :evento, :rol], unique: true,
      where: "selector_tipo = 'evento' AND plantilla_key IS NULL AND plantilla_version IS NULL",
      name: 'idx_regla_flujo_evento_legacy_unico'
  end

  def down
    remove_index :reglas_flujo_efectivo, name: 'idx_regla_flujo_evento_legacy_unico'
    remove_index :reglas_flujo_efectivo, name: 'idx_regla_flujo_evento_version_unico'
    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_efectivo_selector_exacto'
    add_check_constraint :reglas_flujo_efectivo,
      "(selector_tipo = 'evento' AND cuenta_contable_id IS NULL AND length(trim(COALESCE(fuente, ''))) > 0 AND length(trim(COALESCE(evento, ''))) > 0 AND length(trim(COALESCE(rol, ''))) > 0) OR (selector_tipo = 'cuenta_contable' AND cuenta_contable_id IS NOT NULL AND fuente IS NULL AND evento IS NULL AND rol IS NULL)",
      name: 'regla_flujo_efectivo_selector_exacto'
    add_index :reglas_flujo_efectivo,
      [:configuracion_flujo_efectivo_id, :fuente, :evento, :rol], unique: true,
      where: "selector_tipo = 'evento'", name: 'idx_regla_flujo_evento_selector_unico'
    remove_column :reglas_flujo_efectivo, :plantilla_version
    remove_column :reglas_flujo_efectivo, :plantilla_key
  end
end
