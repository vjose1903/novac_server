class AllowFxReceiptAccountingEvidence < ActiveRecord::Migration[7.2]
  def up
    remove_check_constraint :partidas_cuentas_cobrar_divisas, name: 'partida_cxc_divisa_snapshot_valido'
    add_check_constraint :partidas_cuentas_cobrar_divisas, <<~SQL.squish,
      evento IN ('factura', 'cobro', 'nota_credito', 'revaluacion', 'reversa') AND
      lado IN ('debito', 'credito') AND
      fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual', 'valor_en_libros', 'reversa') AND
      importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND
      configuracion_moneda_extranjera_version > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND
      length(trim(idempotency_key)) > 0 AND ((origen_detalle_type IS NULL) = (origen_detalle_id IS NULL))
      SQL
      name: 'partida_cxc_divisa_snapshot_valido'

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

  def down
    remove_check_constraint :partidas_cuentas_cobrar_divisas, name: 'partida_cxc_divisa_snapshot_valido'
    add_check_constraint :partidas_cuentas_cobrar_divisas,
      "evento IN ('factura', 'cobro', 'nota_credito', 'revaluacion', 'reversa') AND lado IN ('debito', 'credito') AND fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual', 'reversa') AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND configuracion_moneda_extranjera_version > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND ((origen_detalle_type IS NULL) = (origen_detalle_id IS NULL))",
      name: 'partida_cxc_divisa_snapshot_valido'

    remove_check_constraint :evidencias_moneda_detalles_asientos, name: 'evidencia_moneda_snapshot_valida'
    add_check_constraint :evidencias_moneda_detalles_asientos, <<~SQL.squish,
      importe_divisa > 0 AND tasa_aplicada > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND
      es_moneda_funcional_snapshot IN (TRUE, FALSE) AND
      fuente_tasa IN ('snapshot_operativo', 'tasa_documento', 'manual', 'reversa', 'apertura') AND
      ((fuente_tasa = 'manual' AND linea_plantilla_asiento_automatico_id IS NULL) OR
       (fuente_tasa <> 'manual' AND linea_plantilla_asiento_automatico_id IS NOT NULL))
      SQL
      name: 'evidencia_moneda_snapshot_valida'
  end
end
