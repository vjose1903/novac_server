class CreateFxSupplierPaymentLedger < ActiveRecord::Migration[7.2]
  def change
    create_table :aplicaciones_pago_factura_divisas do |t|
      t.references :pago_factura_detalle, null: false, foreign_key: { on_delete: :restrict },
        index: { unique: true, name: 'idx_app_cxp_fx_detalle_unico' }
      t.references :pago_factura, null: false, foreign_key: { on_delete: :restrict },
        index: { name: 'idx_app_cxp_fx_pago' }
      t.references :cabecera_factura, null: false, foreign_key: { on_delete: :restrict }
      t.references :suplidor, null: false, foreign_key: { on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :partida_cuenta_pagar_divisa, null: false,
        foreign_key: { to_table: :partidas_cuentas_pagar_divisas, on_delete: :restrict },
        index: { name: 'idx_app_cxp_fx_partida_factura' }
      t.string :divisa_codigo_snapshot, null: false, limit: 30
      t.date :fecha_operacion, null: false
      t.decimal :importe_aplicado_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_carrying_aplicada, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional_liberado, precision: 20, scale: 6, null: false
      t.boolean :liquida_saldo_restante, null: false, default: false
      t.string :idempotency_key, null: false, limit: 180
      t.string :request_key, null: false, limit: 180
      t.string :request_fingerprint, null: false, limit: 128
      t.timestamps
    end

    add_index :aplicaciones_pago_factura_divisas,
      %i[pago_factura_id pago_factura_detalle_id idempotency_key], unique: true,
      name: 'idx_app_cxp_fx_idempotencia_pago_detalle'
    add_index :aplicaciones_pago_factura_divisas, %i[pago_factura_id request_key pago_factura_detalle_id], unique: true,
      name: 'idx_app_cxp_fx_request_detalle'
    add_index :aplicaciones_pago_factura_divisas, %i[pago_factura_id cabecera_factura_id],
      name: 'idx_app_cxp_fx_pago_factura'
    add_check_constraint :aplicaciones_pago_factura_divisas,
      "importe_aplicado_divisa > 0 AND tasa_carrying_aplicada > 0 AND importe_funcional_liberado > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND length(trim(request_key)) > 0 AND length(trim(request_fingerprint)) > 0",
      name: 'app_cxp_fx_snapshot_valido'

    create_table :tenders_pago_factura_divisas do |t|
      t.references :pago_factura, null: false, foreign_key: { on_delete: :restrict },
        index: { unique: true, name: 'idx_tender_cxp_fx_pago_unico' }
      t.references :metodo_de_pago, null: false,
        foreign_key: { to_table: :metodo_de_pago, on_delete: :restrict },
        index: { unique: true, name: 'idx_tender_cxp_fx_metodo_unico' }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :tasa_cambio, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
      t.references :configuracion_moneda_extranjera, null: false,
        foreign_key: { to_table: :configuraciones_monedas_extranjeras, on_delete: :restrict }
      t.references :divisa_funcional, null: false,
        foreign_key: { to_table: :divisas, on_delete: :restrict }
      t.references :cuenta_bancaria, null: false, foreign_key: { on_delete: :restrict }
      t.references :cuenta_contable, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :detalle_asiento_contable, null: false,
        foreign_key: { to_table: :detalles_asientos_contables, on_delete: :restrict },
        index: { unique: true, name: 'idx_tender_cxp_fx_detalle_gl_unico' }
      t.string :divisa_codigo_snapshot, null: false, limit: 30
      t.string :divisa_funcional_codigo_snapshot, null: false, limit: 30
      t.string :cuenta_contable_codigo_snapshot, null: false, limit: 100
      t.bigint :banco_id_snapshot, null: false
      t.string :banco_nombre_snapshot, null: false, limit: 255
      t.string :cuenta_bancaria_numero_snapshot, null: false, limit: 120
      t.string :cuenta_bancaria_descripcion_snapshot, null: false, limit: 255
      t.string :tipo_cuenta_bancaria_descripcion_snapshot, null: false, limit: 120
      t.bigint :cuenta_contable_control_id_snapshot, null: false
      t.string :cuenta_contable_control_codigo_snapshot, null: false, limit: 100
      t.string :rol_contable_snapshot, null: false, limit: 100
      t.string :tercero_type_snapshot
      t.bigint :tercero_id_snapshot
      t.string :entidad_type_snapshot
      t.bigint :entidad_id_snapshot
      t.boolean :cuenta_comun_snapshot, null: false, default: false
      t.string :fuente_tasa, null: false, limit: 40
      t.string :idempotency_key, null: false, limit: 180
      t.string :request_fingerprint, null: false, limit: 128
      t.integer :configuracion_moneda_extranjera_version, null: false
      t.date :fecha_operacion, null: false
      t.date :fecha_tasa, null: false
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional, precision: 20, scale: 6, null: false
      t.timestamps
    end

    add_index :tenders_pago_factura_divisas, :idempotency_key, unique: true,
      name: 'idx_tender_cxp_fx_idempotencia'
    add_index :tenders_pago_factura_divisas, %i[divisa_id fecha_operacion],
      name: 'idx_tender_cxp_fx_divisa_fecha'
    add_check_constraint :tenders_pago_factura_divisas,
      "fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual') AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(divisa_funcional_codigo_snapshot)) > 0 AND length(trim(cuenta_contable_codigo_snapshot)) > 0 AND length(trim(banco_nombre_snapshot)) > 0 AND length(trim(cuenta_bancaria_numero_snapshot)) > 0 AND length(trim(cuenta_bancaria_descripcion_snapshot)) > 0 AND length(trim(tipo_cuenta_bancaria_descripcion_snapshot)) > 0 AND length(trim(cuenta_contable_control_codigo_snapshot)) > 0 AND length(trim(rol_contable_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND length(trim(request_fingerprint)) > 0 AND configuracion_moneda_extranjera_version > 0 AND ((tercero_type_snapshot IS NULL) = (tercero_id_snapshot IS NULL)) AND ((entidad_type_snapshot IS NULL) = (entidad_id_snapshot IS NULL))",
      name: 'tender_cxp_fx_snapshot_valido'

    create_table :reversiones_pago_factura_divisas do |t|
      t.references :pago_factura, null: false, foreign_key: { on_delete: :restrict },
        index: { unique: true, name: 'idx_reversion_cxp_fx_pago_unica' }
      t.references :contabilizacion_automatica_original, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict },
        index: { name: 'idx_reversion_cxp_fx_contab_orig' }
      t.references :contabilizacion_automatica_reversa, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict },
        index: { unique: true, name: 'idx_reversion_cxp_fx_contab_rev' }
      t.references :cabeza_asiento_original, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict },
        index: { name: 'idx_reversion_cxp_fx_asiento_orig' }
      t.references :cabeza_asiento_reverso, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict },
        index: { unique: true, name: 'idx_reversion_cxp_fx_asiento_rev' }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.date :fecha_efectiva, null: false
      t.string :motivo, null: false, limit: 1000
      t.string :request_key, null: false, limit: 180
      t.string :request_fingerprint, null: false, limit: 128
      t.timestamps
    end

    add_index :reversiones_pago_factura_divisas, :request_key, unique: true,
      name: 'idx_reversion_cxp_fx_request'
    add_check_constraint :reversiones_pago_factura_divisas,
      "length(trim(motivo)) > 0 AND length(trim(request_key)) > 0 AND length(trim(request_fingerprint)) > 0",
      name: 'reversion_cxp_fx_snapshot_valido'

    add_reference :partidas_cuentas_pagar_divisas, :pago_factura,
      foreign_key: { on_delete: :restrict }, index: { name: 'idx_partida_cxp_fx_pago' }
    add_reference :partidas_cuentas_pagar_divisas, :pago_factura_detalle,
      foreign_key: { on_delete: :restrict }, index: { name: 'idx_partida_cxp_fx_pago_detalle' }
    add_reference :partidas_cuentas_pagar_divisas, :aplicacion_pago_factura_divisa,
      foreign_key: { to_table: :aplicaciones_pago_factura_divisas, on_delete: :restrict },
      index: { name: 'idx_partida_cxp_fx_aplicacion' }
    add_reference :partidas_cuentas_pagar_divisas, :tender_pago_factura_divisa,
      foreign_key: { to_table: :tenders_pago_factura_divisas, on_delete: :restrict },
      index: { name: 'idx_partida_cxp_fx_tender' }
    add_reference :partidas_cuentas_pagar_divisas, :partida_origen,
      foreign_key: { to_table: :partidas_cuentas_pagar_divisas, on_delete: :restrict },
      index: { name: 'idx_partida_cxp_fx_origen' }
    add_reference :partidas_cuentas_pagar_divisas, :reversion_pago_factura_divisa,
      foreign_key: { to_table: :reversiones_pago_factura_divisas, on_delete: :restrict },
      index: { name: 'idx_partida_cxp_fx_reversion' }

    remove_check_constraint :partidas_cuentas_pagar_divisas,
      expression: "evento = 'factura' AND lado = 'credito' AND fuente_tasa = 'tasa_cambio_por_fecha' AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0",
      name: 'partida_cxp_divisa_snapshot_valido'
    add_check_constraint :partidas_cuentas_pagar_divisas,
      "importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND ((evento = 'factura' AND lado = 'credito' AND fuente_tasa = 'tasa_cambio_por_fecha' AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NULL AND reversion_pago_factura_divisa_id IS NULL) OR (evento = 'pago' AND lado = 'debito' AND fuente_tasa = 'valor_en_libros' AND pago_factura_id IS NOT NULL AND pago_factura_detalle_id IS NOT NULL AND aplicacion_pago_factura_divisa_id IS NOT NULL AND tender_pago_factura_divisa_id IS NOT NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NULL) OR (evento = 'reversa' AND lado = 'credito' AND fuente_tasa = 'reversa' AND pago_factura_id IS NOT NULL AND pago_factura_detalle_id IS NOT NULL AND aplicacion_pago_factura_divisa_id IS NOT NULL AND tender_pago_factura_divisa_id IS NOT NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NOT NULL))",
      name: 'partida_cxp_divisa_snapshot_valido'
    add_index :partidas_cuentas_pagar_divisas,
      %i[aplicacion_pago_factura_divisa_id evento revision], unique: true,
      where: "evento = 'pago'", name: 'idx_cxp_fx_aplicacion_evento_revision'
    add_index :partidas_cuentas_pagar_divisas, :partida_origen_id, unique: true,
      where: "evento = 'reversa'", name: 'idx_cxp_fx_reversa_partida_unica'
    remove_index :partidas_cuentas_pagar_divisas,
      column: %i[cabecera_factura_id evento revision], unique: true,
      name: 'idx_cxp_divisas_factura_evento_revision'
    add_index :partidas_cuentas_pagar_divisas, %i[cabecera_factura_id evento revision], unique: true,
      where: "evento = 'factura'", name: 'idx_cxp_fx_factura_evento_revision'
  end
end
