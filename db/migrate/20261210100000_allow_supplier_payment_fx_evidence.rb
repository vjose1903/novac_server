class AllowSupplierPaymentFxEvidence < ActiveRecord::Migration[7.2]
  def up
    remove_check_constraint :evidencias_moneda_detalles_asientos, name: 'evidencia_moneda_snapshot_valida'
    add_check_constraint :evidencias_moneda_detalles_asientos, <<~SQL.squish,
      importe_divisa > 0 AND tasa_aplicada > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND
      es_moneda_funcional_snapshot IN (TRUE, FALSE) AND
      fuente_tasa IN ('snapshot_operativo', 'tasa_documento', 'manual', 'reversa', 'apertura', 'recibo_fx', 'valor_en_libros', 'pago_suplidor_fx') AND
      ((fuente_tasa = 'manual' AND linea_plantilla_asiento_automatico_id IS NULL) OR
       (fuente_tasa <> 'manual' AND linea_plantilla_asiento_automatico_id IS NOT NULL))
      SQL
      name: 'evidencia_moneda_snapshot_valida'
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'No se puede retirar la fuente si ya hay evidencia de pagos FX a suplidores.' if
      select_value("SELECT 1 FROM evidencias_moneda_detalles_asientos WHERE fuente_tasa = 'pago_suplidor_fx' LIMIT 1")

    remove_check_constraint :evidencias_moneda_detalles_asientos, name: 'evidencia_moneda_snapshot_valida'
    add_check_constraint :evidencias_moneda_detalles_asientos, <<~SQL.squish,
      importe_divisa > 0 AND tasa_aplicada > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND
      es_moneda_funcional_snapshot IN (TRUE, FALSE) AND
      fuente_tasa IN ('snapshot_operativo', 'tasa_documento', 'manual', 'reversa', 'apertura', 'recibo_fx', 'valor_en_libros') AND
      ((fuente_tasa = 'manual' AND linea_plantilla_asiento_automatico_id IS NULL) OR
       (fuente_tasa <> 'manual' AND linea_plantilla_asiento_automatico_id IS NOT NULL))
      SQL
      name: 'evidencia_moneda_snapshot_valida'
  end
end
