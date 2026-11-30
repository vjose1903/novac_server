class CreateLiquidacionesContablesDepositos < ActiveRecord::Migration[7.1]
  def change
    add_column :depositos, :tipo_origen, :string
    add_reference :depositos, :cuenta_contable_contrapartida, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
    add_index :depositos, :tipo_origen
    add_check_constraint :depositos,
      "tipo_origen IS NULL OR tipo_origen IN ('traslado_caja', 'cobro_vinculado', 'otro')",
      name: 'chk_depositos_tipo_origen'
    add_check_constraint :depositos,
      "(tipo_origen = 'otro' AND cuenta_contable_contrapartida_id IS NOT NULL) OR " \
      "(tipo_origen IS DISTINCT FROM 'otro' AND cuenta_contable_contrapartida_id IS NULL)",
      name: 'chk_depositos_contrapartida_por_origen'

    create_table :configuraciones_liquidaciones_depositos do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :motivo, null: false, limit: 500
      t.string :politica_fecha_reversa, null: false
      t.references :user_creacion, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.datetime :publicada_at
      t.timestamps
    end
    add_index :configuraciones_liquidaciones_depositos, :version, unique: true, name: 'idx_config_liq_depositos_version'
    add_index :configuraciones_liquidaciones_depositos, :vigente_desde, unique: true, name: 'idx_config_liq_depositos_vigencia'
    add_check_constraint :configuraciones_liquidaciones_depositos,
      "politica_fecha_reversa IN ('periodo_original', 'siguiente_periodo_abierto')",
      name: 'chk_config_liq_depositos_reversa'

    create_table :origenes_configuracion_liquidaciones_depositos do |t|
      t.references :configuracion_liquidacion_deposito, null: false,
        foreign_key: { to_table: :configuraciones_liquidaciones_depositos, on_delete: :restrict }
      t.string :tipo_origen, null: false
      t.boolean :habilitado, null: false
      t.string :modo_contrapartida, null: false
      t.references :cuenta_contable, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.timestamps
    end
    add_index :origenes_configuracion_liquidaciones_depositos,
      %i[configuracion_liquidacion_deposito_id tipo_origen], unique: true,
      name: 'idx_origenes_config_liq_depositos_unique'
    add_check_constraint :origenes_configuracion_liquidaciones_depositos,
      "tipo_origen IN ('traslado_caja', 'cobro_vinculado', 'otro')",
      name: 'chk_origen_config_liq_depositos_tipo'
    add_check_constraint :origenes_configuracion_liquidaciones_depositos,
      "modo_contrapartida IN ('cuenta_fija', 'cuenta_origen_vinculada', 'seleccion_documento')",
      name: 'chk_origen_config_liq_depositos_modo'
    add_check_constraint :origenes_configuracion_liquidaciones_depositos,
      "(tipo_origen = 'traslado_caja' AND modo_contrapartida = 'cuenta_fija') OR " \
      "(tipo_origen = 'cobro_vinculado' AND modo_contrapartida = 'cuenta_origen_vinculada' AND habilitado = FALSE) OR " \
      "(tipo_origen = 'otro' AND modo_contrapartida = 'seleccion_documento')",
      name: 'chk_origen_config_liq_depositos_tipo_modo'
    add_check_constraint :origenes_configuracion_liquidaciones_depositos,
      "(modo_contrapartida = 'cuenta_fija' AND (habilitado = FALSE OR cuenta_contable_id IS NOT NULL)) OR " \
      "(modo_contrapartida <> 'cuenta_fija' AND cuenta_contable_id IS NULL)",
      name: 'chk_origen_config_liq_depositos_cuenta'

    create_table :liquidaciones_depositos do |t|
      t.references :deposito, null: false, foreign_key: { on_delete: :restrict }
      t.references :configuracion_liquidacion_deposito, null: false,
        foreign_key: { to_table: :configuraciones_liquidaciones_depositos, on_delete: :restrict }
      t.references :origen_configuracion_liquidacion_deposito, null: false,
        foreign_key: { to_table: :origenes_configuracion_liquidaciones_depositos, on_delete: :restrict }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :cuenta_bancaria, null: false, foreign_key: { on_delete: :restrict }
      t.references :cuenta_contable_banco, null: false, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_control_banco, null: false, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_contable_contrapartida, null: false, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_control_contrapartida, null: false, foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :contabilizacion_automatica, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.string :tipo_origen_snapshot, null: false
      t.string :modo_contrapartida_snapshot, null: false
      t.date :fecha_liquidacion, null: false
      t.decimal :monto_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.decimal :monto_funcional, precision: 20, scale: 6, null: false
      t.string :divisa_codigo_snapshot, null: false
      t.string :evidencia_bancaria, null: false, limit: 500
      t.string :politica_fecha_reversa_snapshot, null: false
      t.string :plantilla_key, null: false
      t.integer :plantilla_version, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end
    add_index :liquidaciones_depositos, :deposito_id, unique: true, name: 'idx_liquidaciones_depositos_deposito'
    add_index :liquidaciones_depositos, :request_key, unique: true, name: 'idx_liquidaciones_depositos_request_key'
    add_check_constraint :liquidaciones_depositos,
      "tipo_origen_snapshot IN ('traslado_caja', 'cobro_vinculado', 'otro')",
      name: 'chk_liquidaciones_depositos_tipo'
    add_check_constraint :liquidaciones_depositos,
      "modo_contrapartida_snapshot IN ('cuenta_fija', 'cuenta_origen_vinculada', 'seleccion_documento')",
      name: 'chk_liquidaciones_depositos_modo'
    add_check_constraint :liquidaciones_depositos,
      "monto_divisa > 0 AND tasa_aplicada > 0 AND monto_funcional > 0",
      name: 'chk_liquidaciones_depositos_importes'
    add_check_constraint :liquidaciones_depositos,
      "politica_fecha_reversa_snapshot IN ('periodo_original', 'siguiente_periodo_abierto')",
      name: 'chk_liquidaciones_depositos_reversa'

    create_table :reversiones_liquidaciones_depositos do |t|
      t.references :liquidacion_deposito, null: false,
        foreign_key: { to_table: :liquidaciones_depositos, on_delete: :restrict }, index: { unique: true, name: 'idx_reversion_liq_deposito_unique' }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.references :contabilizacion_automatica, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.date :fecha_efectiva, null: false
      t.string :motivo, null: false, limit: 500
      t.string :evidencia_reverso_bancario, null: false, limit: 500
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end
    add_index :reversiones_liquidaciones_depositos, :request_key, unique: true, name: 'idx_reversiones_liq_depositos_request_key'
  end
end
