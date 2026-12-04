class AddManualCashFlowClassification < ActiveRecord::Migration[7.2]
  def up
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
      ) OR (
        selector_tipo = 'manual' AND cuenta_contable_id IS NULL AND fuente IS NULL AND evento IS NULL AND
        rol IS NULL AND plantilla_key IS NULL AND plantilla_version IS NULL
      )
      SQL
      name: 'regla_flujo_efectivo_selector_exacto'

    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_efectivo_campos_validos'
    add_check_constraint :reglas_flujo_efectivo, <<~SQL.squish,
      actividad IN ('operacion', 'inversion', 'financiamiento', 'transferencia_interna') AND
      length(trim(rubro)) > 0 AND orden > 0 AND
      (ajuste_indirecto IS NULL OR ajuste_indirecto IN ('mantener_signo', 'invertir_signo', 'sin_ajuste')) AND
      ((selector_tipo = 'evento' AND ajuste_indirecto IS NULL) OR
       (selector_tipo = 'cuenta_contable' AND actividad = 'operacion' AND ajuste_indirecto IS NOT NULL) OR
       (selector_tipo = 'manual' AND actividad IN ('operacion', 'inversion', 'financiamiento') AND ajuste_indirecto IS NULL)) AND
      (actividad <> 'transferencia_interna' OR selector_tipo = 'evento')
      SQL
      name: 'regla_flujo_efectivo_campos_validos'

    add_index :reglas_flujo_efectivo,
      'configuracion_flujo_efectivo_id, lower(actividad), lower(rubro)', unique: true,
      where: "selector_tipo = 'manual'", name: 'idx_regla_flujo_manual_rubro_unico'

    create_table :eventos_clasificacion_manual_flujo_efectivo do |t|
      t.references :detalle_asiento_contable, null: true,
        foreign_key: { to_table: :detalles_asientos_contables, on_delete: :nullify }
      t.bigint :detalle_id_snapshot, null: false
      t.bigint :cabeza_asiento_id_snapshot, null: false
      t.references :regla_flujo_efectivo, null: true,
        foreign_key: { to_table: :reglas_flujo_efectivo, on_delete: :restrict }
      t.references :usuario, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.string :accion, null: false, limit: 30
      t.date :fecha_equivalente_snapshot, null: false
      t.bigint :cuenta_contable_id_snapshot, null: false
      t.decimal :valor_debito_snapshot, precision: 20, scale: 6
      t.decimal :valor_credito_snapshot, precision: 20, scale: 6
      t.timestamps
    end
    add_check_constraint :eventos_clasificacion_manual_flujo_efectivo,
      "accion IN ('asignada', 'reclasificada', 'retirada', 'eliminada') AND (accion NOT IN ('asignada', 'reclasificada') OR regla_flujo_efectivo_id IS NOT NULL)",
      name: 'evento_clasificacion_manual_efe_valido'
    add_index :eventos_clasificacion_manual_flujo_efectivo,
      %i[detalle_id_snapshot id], name: 'idx_eventos_clasificacion_manual_efe_detalle'
    add_index :eventos_clasificacion_manual_flujo_efectivo,
      :detalle_asiento_contable_id, name: 'idx_eventos_clasificacion_manual_efe_detalle_fk'
  end

  def down
    if table_exists?(:eventos_clasificacion_manual_flujo_efectivo) &&
        select_value('SELECT 1 FROM eventos_clasificacion_manual_flujo_efectivo LIMIT 1')
      raise ActiveRecord::IrreversibleMigration, 'El historial EFE manual es append-only y no puede eliminarse.'
    end
    if table_exists?(:reglas_flujo_efectivo) && select_value("SELECT 1 FROM reglas_flujo_efectivo WHERE selector_tipo = 'manual' LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, 'Retire las reglas manuales mediante una nueva configuración antes de revertir.'
    end

    drop_table :eventos_clasificacion_manual_flujo_efectivo if table_exists?(:eventos_clasificacion_manual_flujo_efectivo)
    remove_index :reglas_flujo_efectivo, name: 'idx_regla_flujo_manual_rubro_unico'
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
    remove_check_constraint :reglas_flujo_efectivo, name: 'regla_flujo_efectivo_selector_exacto'
    add_check_constraint :reglas_flujo_efectivo, <<~SQL.squish,
      (
        selector_tipo = 'evento' AND cuenta_contable_id IS NULL AND
        length(trim(COALESCE(fuente, ''))) > 0 AND length(trim(COALESCE(evento, ''))) > 0 AND
        length(trim(COALESCE(rol, ''))) > 0 AND
        ((plantilla_key IS NULL AND plantilla_version IS NULL) OR
          (length(trim(plantilla_key)) > 0 AND plantilla_version IS NOT NULL AND plantilla_version > 0)
        )
      ) OR (
        selector_tipo = 'cuenta_contable' AND cuenta_contable_id IS NOT NULL AND
        fuente IS NULL AND evento IS NULL AND rol IS NULL AND plantilla_key IS NULL AND plantilla_version IS NULL
      )
      SQL
      name: 'regla_flujo_efectivo_selector_exacto'
  end
end
