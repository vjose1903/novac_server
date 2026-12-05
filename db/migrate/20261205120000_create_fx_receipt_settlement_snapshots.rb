class CreateFxReceiptSettlementSnapshots < ActiveRecord::Migration[7.2]
  def change
    create_table :aplicaciones_recibo_divisas do |t|
      t.references :detalle_recibo, null: false, foreign_key: { on_delete: :restrict }
      t.references :recibos_ingreso, null: false, foreign_key: { on_delete: :restrict }
      t.references :cabecera_factura, null: false, foreign_key: { on_delete: :restrict }
      t.references :cliente, null: false, foreign_key: { on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :partida_cuenta_cobrar_divisa, null: false,
        foreign_key: { to_table: :partidas_cuentas_cobrar_divisas, on_delete: :restrict }
      t.string :divisa_codigo_snapshot, null: false, limit: 30
      t.date :fecha_operacion, null: false
      t.decimal :importe_aplicado_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_carrying_aplicada, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional_liberado, precision: 20, scale: 6, null: false
      t.string :idempotency_key, null: false, limit: 180
      t.timestamps
    end

    add_index :aplicaciones_recibo_divisas, :detalle_recibo_id, unique: true,
      name: 'idx_aplicacion_recibo_divisa_detalle_unico'
    add_index :aplicaciones_recibo_divisas, :partida_cuenta_cobrar_divisa_id, unique: true,
      name: 'idx_aplicacion_recibo_divisa_partida_unica'
    add_index :aplicaciones_recibo_divisas, :idempotency_key, unique: true,
      name: 'idx_aplicacion_recibo_divisa_idempotencia'
    add_index :aplicaciones_recibo_divisas, %i[recibos_ingreso_id cabecera_factura_id]
    add_check_constraint :aplicaciones_recibo_divisas,
      "importe_aplicado_divisa > 0 AND tasa_carrying_aplicada > 0 AND importe_funcional_liberado > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0",
      name: 'aplicacion_recibo_divisa_snapshot_valido'

    create_table :tenders_recibo_divisas do |t|
      t.references :metodo_de_pago, null: false,
        foreign_key: { to_table: :metodo_de_pago, on_delete: :restrict }
      t.references :recibos_ingreso, null: false, foreign_key: { on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :tasa_cambio, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
      t.references :configuracion_moneda_extranjera,
        foreign_key: { to_table: :configuraciones_monedas_extranjeras, on_delete: :restrict }
      t.references :divisa_funcional, null: false,
        foreign_key: { to_table: :divisas, on_delete: :restrict }
      t.string :divisa_codigo_snapshot, null: false, limit: 30
      t.string :divisa_funcional_codigo_snapshot, null: false, limit: 30
      t.string :fuente_tasa, null: false, limit: 40
      t.string :idempotency_key, null: false, limit: 180
      t.integer :configuracion_moneda_extranjera_version
      t.date :fecha_operacion, null: false
      t.date :fecha_tasa, null: false
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional, precision: 20, scale: 6, null: false
      t.timestamps
    end

    add_index :tenders_recibo_divisas, :metodo_de_pago_id, unique: true,
      name: 'idx_tender_recibo_divisa_metodo_pago_unico'
    add_index :tenders_recibo_divisas, :idempotency_key, unique: true,
      name: 'idx_tender_recibo_divisa_idempotencia'
    add_index :tenders_recibo_divisas, %i[recibos_ingreso_id divisa_id fecha_operacion],
      name: 'idx_tender_recibo_divisa_recibo_moneda_fecha'
    add_check_constraint :tenders_recibo_divisas,
      "fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual') AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(divisa_funcional_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND ((configuracion_moneda_extranjera_id IS NULL) = (configuracion_moneda_extranjera_version IS NULL)) AND (configuracion_moneda_extranjera_version IS NULL OR configuracion_moneda_extranjera_version > 0)",
      name: 'tender_recibo_divisa_snapshot_valido'

    create_table :distribuciones_tenders_aplicaciones_divisas do |t|
      t.references :recibos_ingreso, null: false, foreign_key: { on_delete: :restrict }
      t.references :tender_recibo_divisa, null: false,
        foreign_key: { to_table: :tenders_recibo_divisas, on_delete: :restrict }
      t.references :aplicacion_recibo_divisa, null: false,
        foreign_key: { to_table: :aplicaciones_recibo_divisas, on_delete: :restrict }
      t.string :divisa_codigo_snapshot, null: false, limit: 30
      t.decimal :importe_tender_divisa, precision: 20, scale: 6, null: false
      t.decimal :importe_aplicado_divisa, precision: 20, scale: 6, null: false
      t.decimal :importe_funcional_recibido, precision: 20, scale: 6, null: false
      t.decimal :importe_funcional_liberado, precision: 20, scale: 6, null: false
      t.string :idempotency_key, null: false, limit: 220
      t.timestamps
    end

    add_index :distribuciones_tenders_aplicaciones_divisas,
      %i[tender_recibo_divisa_id aplicacion_recibo_divisa_id], unique: true,
      name: 'idx_distribucion_tender_aplicacion_unica'
    add_index :distribuciones_tenders_aplicaciones_divisas, :idempotency_key, unique: true,
      name: 'idx_distribucion_tender_aplicacion_idempotencia'
    add_index :distribuciones_tenders_aplicaciones_divisas, :recibos_ingreso_id,
      name: 'idx_distribucion_tender_aplicacion_recibo'
    add_check_constraint :distribuciones_tenders_aplicaciones_divisas,
      "importe_tender_divisa > 0 AND importe_aplicado_divisa > 0 AND importe_funcional_recibido > 0 AND importe_funcional_liberado > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND importe_tender_divisa = importe_aplicado_divisa",
      name: 'distribucion_tender_aplicacion_divisa_valida'
  end
end
