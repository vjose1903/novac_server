class AddFxBankReconciliationPolicyAndSnapshots < ActiveRecord::Migration[7.2]
  def change
    add_column :politicas_monedas_extranjeras, :tratamiento_apertura, :string, limit: 40
    add_column :politicas_monedas_extranjeras, :tratamiento_cierre, :string, limit: 40
    add_column :politicas_monedas_extranjeras, :politica_reversa, :string, limit: 40

    remove_check_constraint :politicas_monedas_extranjeras, name: 'politica_moneda_extranjera_valida'
    add_check_constraint :politicas_monedas_extranjeras,
      "(evento_key IN ('factura_venta', 'recibo_ingreso', 'pago_suplidor_fx', 'conciliacion_bancaria_fx')) AND " \
      "(fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual')) AND " \
      "((evento_key = 'factura_venta' AND cuenta_ganancia_realizada_id IS NULL AND cuenta_perdida_realizada_id IS NULL AND tratamiento_apertura IS NULL AND tratamiento_cierre IS NULL AND politica_reversa IS NULL) OR " \
      "(evento_key IN ('recibo_ingreso', 'pago_suplidor_fx') AND cuenta_ganancia_realizada_id IS NOT NULL AND cuenta_perdida_realizada_id IS NOT NULL AND cuenta_ganancia_realizada_id <> cuenta_perdida_realizada_id AND tratamiento_apertura IS NULL AND tratamiento_cierre IS NULL AND politica_reversa IS NULL) OR " \
      "(evento_key = 'conciliacion_bancaria_fx' AND cuenta_ganancia_realizada_id IS NOT NULL AND cuenta_perdida_realizada_id IS NOT NULL AND cuenta_ganancia_realizada_id <> cuenta_perdida_realizada_id AND tratamiento_apertura IN ('conservar_libro', 'revaluar_apertura') AND tratamiento_cierre IN ('bloquear_diferencia', 'ajustar_diferencia') AND politica_reversa IN ('sin_reversa', 'primer_dia_siguiente_periodo')))" ,
      name: 'politica_moneda_extranjera_valida'

    add_reference :conciliaciones_bancarias, :configuracion_moneda_extranjera,
      foreign_key: { to_table: :configuraciones_monedas_extranjeras, on_delete: :restrict }
    add_column :conciliaciones_bancarias, :tasa_apertura_snapshot, :decimal, precision: 20, scale: 10
    add_column :conciliaciones_bancarias, :tasa_cierre_snapshot, :decimal, precision: 20, scale: 10
    add_reference :conciliaciones_bancarias, :tasa_cambio_apertura, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
    add_reference :conciliaciones_bancarias, :tasa_cambio_cierre, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
    add_column :conciliaciones_bancarias, :fecha_tasa_apertura, :date
    add_column :conciliaciones_bancarias, :fecha_tasa_cierre, :date
    add_column :conciliaciones_bancarias, :fuente_tasa_snapshot, :string, limit: 40
    add_column :conciliaciones_bancarias, :saldo_inicial_funcional_snapshot, :decimal, precision: 20, scale: 6
    add_column :conciliaciones_bancarias, :saldo_final_funcional_snapshot, :decimal, precision: 20, scale: 6
    add_reference :conciliaciones_bancarias, :asiento_revaluacion_apertura, foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
    add_reference :conciliaciones_bancarias, :asiento_revaluacion_cierre, foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
    add_reference :conciliaciones_bancarias, :asiento_reversa_revaluacion, foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }

    add_column :conciliaciones_bancarias_matches, :divisa_id_snapshot, :bigint
    add_column :conciliaciones_bancarias_matches, :divisa_codigo_snapshot, :string, limit: 20
    add_column :conciliaciones_bancarias_matches, :monto_divisa_snapshot, :decimal, precision: 20, scale: 6
    add_column :conciliaciones_bancarias_matches, :tasa_snapshot, :decimal, precision: 20, scale: 10
    add_foreign_key :conciliaciones_bancarias_matches, :divisas, column: :divisa_id_snapshot, on_delete: :restrict

    create_table :reversiones_conciliaciones_bancarias do |t|
      t.references :conciliacion_bancaria, null: false,
        foreign_key: { to_table: :conciliaciones_bancarias, on_delete: :restrict }, index: { unique: true }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.references :contabilizacion_automatica, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.string :request_key, null: false, limit: 128
      t.string :request_fingerprint, null: false, limit: 64
      t.date :fecha_efectiva, null: false
      t.string :motivo, null: false, limit: 500
      t.string :plantilla_key, null: false, limit: 100
      t.integer :plantilla_version, null: false
      t.timestamps
    end
    add_index :reversiones_conciliaciones_bancarias, :request_key, unique: true,
      name: 'idx_reversion_conciliacion_request_key'

    add_check_constraint :conciliaciones_bancarias,
      "(divisa_id IS NOT NULL AND configuracion_moneda_extranjera_id IS NULL AND fuente_tasa_snapshot IS NULL AND tasa_apertura_snapshot IS NULL AND tasa_cierre_snapshot IS NULL AND tasa_cambio_apertura_id IS NULL AND tasa_cambio_cierre_id IS NULL AND fecha_tasa_apertura IS NULL AND fecha_tasa_cierre IS NULL AND saldo_inicial_funcional_snapshot IS NULL AND saldo_final_funcional_snapshot IS NULL AND asiento_revaluacion_apertura_id IS NULL AND asiento_revaluacion_cierre_id IS NULL AND asiento_reversa_revaluacion_id IS NULL) OR " \
      "(configuracion_moneda_extranjera_id IS NOT NULL AND fuente_tasa_snapshot IN ('tasa_cambio_por_fecha', 'captura_manual') AND tasa_apertura_snapshot > 0 AND fecha_tasa_apertura IS NOT NULL AND saldo_inicial_funcional_snapshot IS NOT NULL AND (tasa_cambio_apertura_id IS NOT NULL OR fuente_tasa_snapshot = 'captura_manual'))",
      name: 'chk_conciliacion_fx_apertura_snapshot'
    add_check_constraint :conciliaciones_bancarias,
      "(configuracion_moneda_extranjera_id IS NULL) OR (estado <> 'cerrada') OR (tasa_cierre_snapshot > 0 AND fecha_tasa_cierre IS NOT NULL AND saldo_final_funcional_snapshot IS NOT NULL AND (tasa_cambio_cierre_id IS NOT NULL OR fuente_tasa_snapshot = 'captura_manual'))",
      name: 'chk_conciliacion_fx_cierre_snapshot'
  end
end
