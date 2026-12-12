class AllowFxDepositAccountingEvidence < ActiveRecord::Migration[7.2]
  CHECK_NAME = 'evidencia_moneda_snapshot_valida'.freeze
  EXPRESSION = <<~SQL.squish.freeze
    importe_divisa > 0 AND tasa_aplicada > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND
    es_moneda_funcional_snapshot IN (TRUE, FALSE) AND
    fuente_tasa IN ('snapshot_operativo', 'tasa_documento', 'manual', 'reversa', 'apertura', 'recibo_fx', 'valor_en_libros', 'pago_suplidor_fx', 'deposito_fx') AND
    ((fuente_tasa = 'manual' AND linea_plantilla_asiento_automatico_id IS NULL) OR
     (fuente_tasa <> 'manual' AND linea_plantilla_asiento_automatico_id IS NOT NULL))
  SQL
  PREVIOUS_EXPRESSION = <<~SQL.squish.freeze
    importe_divisa > 0 AND tasa_aplicada > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND
    es_moneda_funcional_snapshot IN (TRUE, FALSE) AND
    fuente_tasa IN ('snapshot_operativo', 'tasa_documento', 'manual', 'reversa', 'apertura', 'recibo_fx', 'valor_en_libros', 'pago_suplidor_fx') AND
    ((fuente_tasa = 'manual' AND linea_plantilla_asiento_automatico_id IS NULL) OR
     (fuente_tasa <> 'manual' AND linea_plantilla_asiento_automatico_id IS NOT NULL))
  SQL

  def up
    remove_check_constraint :evidencias_moneda_detalles_asientos, name: CHECK_NAME
    add_check_constraint :evidencias_moneda_detalles_asientos, EXPRESSION, name: CHECK_NAME
  end

  def down
    if select_value("SELECT 1 FROM evidencias_moneda_detalles_asientos WHERE fuente_tasa = 'deposito_fx' LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, 'No se puede retirar la fuente con evidencia FX de depósitos persistida.'
    end

    remove_check_constraint :evidencias_moneda_detalles_asientos, name: CHECK_NAME
    add_check_constraint :evidencias_moneda_detalles_asientos, PREVIOUS_EXPRESSION, name: CHECK_NAME
  end
end
