class CreatePartidasCuentasPagarDivisas < ActiveRecord::Migration[7.2]
  def change
    create_table :partidas_cuentas_pagar_divisas do |t|
      t.references :cabecera_factura, null: false, foreign_key: { on_delete: :restrict }
      t.references :suplidor, null: false, foreign_key: { on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :tasa_cambio, null: false, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
      t.references :detalle_asiento_contable, null: false,
        foreign_key: { to_table: :detalles_asientos_contables, on_delete: :restrict }
      t.string :evento, null: false, limit: 30
      t.string :lado, null: false, limit: 10
      t.string :fuente_tasa, null: false, limit: 40
      t.string :divisa_codigo_snapshot, null: false, limit: 30
      t.string :idempotency_key, null: false, limit: 160
      t.integer :revision, null: false, default: 1
      t.date :fecha_operacion, null: false
      t.date :fecha_tasa, null: false
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional, precision: 20, scale: 6, null: false
      t.timestamps
    end

    add_index :partidas_cuentas_pagar_divisas, :idempotency_key, unique: true,
      name: 'idx_cxp_divisas_idempotencia_unica'
    add_index :partidas_cuentas_pagar_divisas, %i[cabecera_factura_id evento revision], unique: true,
      name: 'idx_cxp_divisas_factura_evento_revision'
    add_index :partidas_cuentas_pagar_divisas, %i[suplidor_id divisa_id fecha_operacion],
      name: 'idx_cxp_divisas_suplidor_moneda_fecha'
    add_index :partidas_cuentas_pagar_divisas, :detalle_asiento_contable_id, unique: true,
      name: 'idx_cxp_divisas_detalle_gl_unico'
    add_check_constraint :partidas_cuentas_pagar_divisas,
      "evento = 'factura' AND lado = 'credito' AND fuente_tasa = 'tasa_cambio_por_fecha' AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0",
      name: 'partida_cxp_divisa_snapshot_valido'
  end
end
