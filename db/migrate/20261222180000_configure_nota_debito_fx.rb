class ConfigureNotaDebitoFx < ActiveRecord::Migration[7.2]
  def up
    add_column :configuraciones_reconocimiento_notas_credito, :tasa, :string
    add_column :configuraciones_reconocimiento_notas_credito, :representacion_fiscal, :string
    add_column :configuraciones_reconocimiento_notas_credito, :evidencia_autorizacion_fiscal, :string
    remove_check_constraint :partidas_cuentas_cobrar_divisas, name: 'partida_cxc_divisa_snapshot_valido'
    add_check_constraint :partidas_cuentas_cobrar_divisas, <<~SQL.squish, name: 'partida_cxc_divisa_snapshot_valido'
      (evento IN ('factura','cobro','nota_credito','nota_debito','revaluacion','reversa') AND
       lado IN ('debito','credito') AND fuente_tasa IN ('tasa_cambio_por_fecha','captura_manual','valor_en_libros','reversa') AND
       importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND
       configuracion_moneda_extranjera_version > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND
       length(trim(idempotency_key)) > 0 AND ((origen_detalle_type IS NULL) = (origen_detalle_id IS NULL))) OR
      (evento = 'apertura' AND lado = 'debito' AND fuente_tasa = 'apertura' AND apertura_auxiliar_documento_id IS NOT NULL AND
       importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0) OR
      (evento IN ('revaluacion','reversa_revaluacion') AND fuente_tasa IN ('tasa_cambio_por_fecha','captura_manual','reversa') AND
       lado IN ('debito','credito') AND importe_divisa = 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0 AND
       linea_revaluacion_auxiliar_fx_id IS NOT NULL AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0)
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Las partidas y políticas FX conservan evidencia histórica.'
  end
end
