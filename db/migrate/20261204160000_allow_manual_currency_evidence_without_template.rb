class AllowManualCurrencyEvidenceWithoutTemplate < ActiveRecord::Migration[7.2]
  def up
    change_column_null :evidencias_moneda_detalles_asientos,
      :linea_plantilla_asiento_automatico_id, true

    remove_check_constraint :evidencias_moneda_detalles_asientos,
      name: 'evidencia_moneda_snapshot_valida'
    add_check_constraint :evidencias_moneda_detalles_asientos, <<~SQL.squish,
      importe_divisa > 0 AND tasa_aplicada > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND
      es_moneda_funcional_snapshot IN (TRUE, FALSE) AND
      fuente_tasa IN ('snapshot_operativo', 'tasa_documento', 'manual', 'reversa', 'apertura') AND
      ((fuente_tasa = 'manual' AND linea_plantilla_asiento_automatico_id IS NULL) OR
       (fuente_tasa <> 'manual' AND linea_plantilla_asiento_automatico_id IS NOT NULL))
      SQL
      name: 'evidencia_moneda_snapshot_valida'
  end

  def down
    remove_check_constraint :evidencias_moneda_detalles_asientos,
      name: 'evidencia_moneda_snapshot_valida'
    change_column_null :evidencias_moneda_detalles_asientos,
      :linea_plantilla_asiento_automatico_id, false
    add_check_constraint :evidencias_moneda_detalles_asientos,
      "importe_divisa > 0 AND tasa_aplicada > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND es_moneda_funcional_snapshot IN (TRUE, FALSE) AND fuente_tasa IN ('snapshot_operativo', 'tasa_documento', 'manual', 'reversa', 'apertura')",
      name: 'evidencia_moneda_snapshot_valida'
  end
end
