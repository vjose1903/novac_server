class CreateConfiguracionMonedaExtranjera < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_monedas_extranjeras do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :motivo, null: false, limit: 500
      t.references :user_creacion, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      # Nil means that this version is still an unpublished draft. Publishing
      # remains unavailable until every FX consumer is implemented.
      t.datetime :publicada_at
      t.timestamps
    end

    add_index :configuraciones_monedas_extranjeras, :version, unique: true,
      name: 'idx_config_moneda_extranjera_version_unica'
    add_index :configuraciones_monedas_extranjeras, :vigente_desde, unique: true,
      name: 'idx_config_moneda_extranjera_vigencia_unica'

    create_table :politicas_monedas_extranjeras do |t|
      t.references :configuracion_moneda_extranjera, null: false,
        foreign_key: { to_table: :configuraciones_monedas_extranjeras, on_delete: :restrict }
      t.string :evento_key, null: false, limit: 60
      t.string :fuente_tasa, null: false, limit: 40
      t.timestamps
    end

    add_index :politicas_monedas_extranjeras,
      %i[configuracion_moneda_extranjera_id evento_key], unique: true,
      name: 'idx_politica_moneda_extranjera_evento'
    add_check_constraint :politicas_monedas_extranjeras,
      "evento_key = 'factura_venta' AND fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual')",
      name: 'politica_moneda_extranjera_valida'

    create_table :partidas_cuentas_cobrar_divisas do |t|
      t.references :cabecera_factura, null: false,
        foreign_key: { on_delete: :restrict }
      t.references :cliente, null: false, foreign_key: { on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :tasa_cambio, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
      t.references :configuracion_moneda_extranjera, null: false,
        foreign_key: { to_table: :configuraciones_monedas_extranjeras, on_delete: :restrict }
      t.references :detalle_asiento_contable,
        foreign_key: { to_table: :detalles_asientos_contables, on_delete: :restrict }
      t.references :partida_origen,
        foreign_key: { to_table: :partidas_cuentas_cobrar_divisas, on_delete: :restrict }
      t.string :evento, null: false, limit: 30
      t.string :lado, null: false, limit: 10
      t.string :fuente_tasa, null: false, limit: 40
      t.string :divisa_codigo_snapshot, null: false, limit: 30
      t.string :idempotency_key, null: false, limit: 160
      t.string :origen_type, null: false, limit: 100
      t.bigint :origen_id, null: false
      t.string :origen_detalle_type, limit: 100
      t.bigint :origen_detalle_id
      t.integer :configuracion_moneda_extranjera_version, null: false
      t.date :fecha_operacion, null: false
      t.date :fecha_tasa, null: false
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional, precision: 20, scale: 6, null: false
      t.timestamps
    end

    add_index :partidas_cuentas_cobrar_divisas, :idempotency_key, unique: true,
      name: 'idx_cxc_divisas_idempotencia_unica'
    add_index :partidas_cuentas_cobrar_divisas, %i[cabecera_factura_id fecha_operacion id],
      name: 'idx_cxc_divisas_factura_fecha'
    add_index :partidas_cuentas_cobrar_divisas, %i[cliente_id divisa_id fecha_operacion],
      name: 'idx_cxc_divisas_cliente_moneda_fecha'
    add_index :partidas_cuentas_cobrar_divisas, %i[origen_type origen_id origen_detalle_type origen_detalle_id],
      name: 'idx_cxc_divisas_origen'
    add_index :partidas_cuentas_cobrar_divisas, :detalle_asiento_contable_id, unique: true,
      where: 'detalle_asiento_contable_id IS NOT NULL', name: 'idx_cxc_divisas_detalle_gl_unico'
    add_check_constraint :partidas_cuentas_cobrar_divisas,
      "evento IN ('factura', 'cobro', 'nota_credito', 'revaluacion', 'reversa') AND lado IN ('debito', 'credito') AND fuente_tasa IN ('tasa_cambio_por_fecha', 'captura_manual', 'reversa') AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND configuracion_moneda_extranjera_version > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0 AND ((origen_detalle_type IS NULL) = (origen_detalle_id IS NULL))",
      name: 'partida_cxc_divisa_snapshot_valido'
  end
end
