class AllowReversaFacturaCxpFx < ActiveRecord::Migration[7.2]
  def up
    tabla = :partidas_cuentas_pagar_divisas
    nombre = 'partida_cxp_divisa_snapshot_valido'
    anterior = connection.select_value("SELECT pg_get_expr(conbin, conrelid) FROM pg_constraint WHERE conname = #{connection.quote(nombre)} AND conrelid = #{connection.quote(tabla.to_s)}::regclass")
    raise "No existe la restricción #{nombre}" unless anterior

    remove_check_constraint tabla, name: nombre
    add_check_constraint tabla, "(#{anterior}) OR (evento = 'reversa_factura' AND lado = 'debito' AND fuente_tasa = 'reversa' AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND partida_origen_id IS NOT NULL AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL)", name: nombre
    add_index tabla, :partida_origen_id, unique: true, where: "evento = 'reversa_factura'", name: 'idx_cxp_fx_reversa_factura_unica'
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Las reversas forman parte del historial contable.'
  end
end
