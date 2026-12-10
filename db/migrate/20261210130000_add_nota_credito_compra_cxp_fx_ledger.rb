class AddNotaCreditoCompraCxpFxLedger < ActiveRecord::Migration[7.2]
  def change
    create_table :reversiones_notas_credito_compras do |t|
      t.references :nota_credito_compra, null: false,
        foreign_key: { to_table: :notas_credito_compras, on_delete: :restrict },
        index: { unique: true, name: 'idx_rev_ncc_fx_nota_unica' }
      t.references :contabilizacion_automatica_original, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict },
        index: { name: 'idx_rev_ncc_fx_contab_orig' }
      t.references :contabilizacion_automatica_reversa, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict },
        index: { unique: true, name: 'idx_rev_ncc_fx_contab_rev' }
      t.references :cabeza_asiento_original, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict },
        index: { name: 'idx_rev_ncc_fx_asiento_orig' }
      t.references :cabeza_asiento_reverso, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict },
        index: { unique: true, name: 'idx_rev_ncc_fx_asiento_rev' }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.date :fecha_efectiva, null: false
      t.string :motivo, null: false, limit: 1000
      t.string :request_key, null: false, limit: 180
      t.string :request_fingerprint, null: false, limit: 128
      t.timestamps
    end

    add_index :reversiones_notas_credito_compras, :request_key, unique: true,
      name: 'idx_rev_ncc_fx_request'
    add_check_constraint :reversiones_notas_credito_compras,
      "length(trim(motivo)) > 0 AND length(trim(request_key)) > 0 AND length(trim(request_fingerprint)) > 0",
      name: 'rev_ncc_fx_snapshot_valido'

    add_reference :partidas_cuentas_pagar_divisas, :nota_credito_compra,
      foreign_key: { to_table: :notas_credito_compras, on_delete: :restrict },
      index: { name: 'idx_partida_cxp_fx_nota_compra' }
    add_reference :partidas_cuentas_pagar_divisas, :reversion_nota_credito_compra,
      foreign_key: { to_table: :reversiones_notas_credito_compras, on_delete: :restrict },
      index: { name: 'idx_partida_cxp_fx_rev_nota' }

    remove_check_constraint :partidas_cuentas_pagar_divisas,
      expression: "importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND ((evento = 'factura' AND lado = 'credito' AND fuente_tasa = 'tasa_cambio_por_fecha' AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NULL AND reversion_pago_factura_divisa_id IS NULL) OR (evento = 'pago' AND lado = 'debito' AND fuente_tasa = 'valor_en_libros' AND pago_factura_id IS NOT NULL AND pago_factura_detalle_id IS NOT NULL AND aplicacion_pago_factura_divisa_id IS NOT NULL AND tender_pago_factura_divisa_id IS NOT NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NULL) OR (evento = 'reversa' AND lado = 'credito' AND fuente_tasa = 'reversa' AND pago_factura_id IS NOT NULL AND pago_factura_detalle_id IS NOT NULL AND aplicacion_pago_factura_divisa_id IS NOT NULL AND tender_pago_factura_divisa_id IS NOT NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NOT NULL))",
      name: 'partida_cxp_divisa_snapshot_valido'
    add_check_constraint :partidas_cuentas_pagar_divisas,
      "importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND ((evento = 'factura' AND lado = 'credito' AND fuente_tasa = 'tasa_cambio_por_fecha' AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL) OR (evento = 'pago' AND lado = 'debito' AND fuente_tasa = 'valor_en_libros' AND pago_factura_id IS NOT NULL AND pago_factura_detalle_id IS NOT NULL AND aplicacion_pago_factura_divisa_id IS NOT NULL AND tender_pago_factura_divisa_id IS NOT NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL) OR (evento = 'reversa' AND lado = 'credito' AND fuente_tasa = 'reversa' AND pago_factura_id IS NOT NULL AND pago_factura_detalle_id IS NOT NULL AND aplicacion_pago_factura_divisa_id IS NOT NULL AND tender_pago_factura_divisa_id IS NOT NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NOT NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL) OR (evento = 'nota_credito_compra' AND lado = 'debito' AND fuente_tasa = 'valor_en_libros' AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NOT NULL AND reversion_nota_credito_compra_id IS NULL) OR (evento = 'reversa_nota_credito_compra' AND lado = 'credito' AND fuente_tasa = 'reversa' AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NOT NULL))",
      name: 'partida_cxp_divisa_snapshot_valido'

    add_index :partidas_cuentas_pagar_divisas, %i[nota_credito_compra_id evento revision], unique: true,
      where: "evento = 'nota_credito_compra'", name: 'idx_cxp_fx_nota_evento_revision'
    add_index :partidas_cuentas_pagar_divisas, :partida_origen_id, unique: true,
      where: "evento = 'reversa_nota_credito_compra'", name: 'idx_cxp_fx_reversa_nota_unica'
  end
end
