class CreateLiquidacionesContablesTransferencias < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_liquidaciones_transferencias do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :motivo, null: false
      t.references :cuenta_contable_transito, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.string :politica_fecha_reversa, null: false
      t.references :user_creacion, null: false,
        foreign_key: { to_table: :users, on_delete: :restrict }
      t.datetime :publicada_at, null: false
      t.timestamps
    end

    add_index :configuraciones_liquidaciones_transferencias, :version, unique: true,
      name: 'idx_config_liquidaciones_transferencia_version'
    add_index :configuraciones_liquidaciones_transferencias, :vigente_desde, unique: true,
      name: 'idx_config_liquidaciones_transferencia_vigencia'
    add_check_constraint :configuraciones_liquidaciones_transferencias,
      "version > 0 AND length(trim(motivo)) > 0 AND politica_fecha_reversa IN ('periodo_original', 'siguiente_periodo_abierto')",
      name: 'config_liquidacion_transferencia_valida'

    create_table :liquidaciones_transferencias do |t|
      t.references :transferencia, null: false,
        foreign_key: { to_table: :transferencias, on_delete: :restrict }
      t.string :pierna, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.references :user, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.date :fecha_liquidacion, null: false
      t.decimal :monto_divisa, precision: 20, scale: 6, null: false
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.decimal :monto_funcional, precision: 20, scale: 6, null: false
      t.references :cuenta_bancaria, null: false,
        foreign_key: { to_table: :cuentas_bancarias, on_delete: :restrict }
      t.references :cuenta_contable_banco, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_control_banco, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_contable_transito, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :cuenta_control_transito, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.references :configuracion_liquidacion_transferencia, null: false,
        foreign_key: { to_table: :configuraciones_liquidaciones_transferencias, on_delete: :restrict }
      t.string :politica_fecha_reversa_snapshot, null: false
      t.string :plantilla_key, null: false
      t.integer :plantilla_version, null: false
      t.references :contabilizacion_automatica, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.timestamps
    end

    add_index :liquidaciones_transferencias, [:transferencia_id, :pierna], unique: true,
      name: 'idx_liquidacion_transferencia_pierna'
    add_index :liquidaciones_transferencias, :request_key, unique: true,
      name: 'idx_liquidacion_transferencia_request_key'
    add_index :liquidaciones_transferencias, :contabilizacion_automatica_id, unique: true,
      name: 'idx_liquidacion_transferencia_posting'
    add_check_constraint :liquidaciones_transferencias,
      "pierna IN ('salida', 'entrada') AND length(trim(request_key)) > 0 AND length(trim(request_fingerprint)) > 0 AND monto_divisa > 0 AND tasa_aplicada > 0 AND monto_funcional > 0 AND plantilla_version > 0 AND politica_fecha_reversa_snapshot IN ('periodo_original', 'siguiente_periodo_abierto')",
      name: 'liquidacion_transferencia_snapshot_valido'

    create_table :reversiones_liquidaciones_transferencias do |t|
      t.references :liquidacion_transferencia, null: false,
        foreign_key: { to_table: :liquidaciones_transferencias, on_delete: :restrict }
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.string :motivo, null: false
      t.string :evidencia_reverso_bancario, null: false
      t.date :fecha_efectiva, null: false
      t.references :user, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.references :contabilizacion_automatica, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.timestamps
    end

    add_index :reversiones_liquidaciones_transferencias, :liquidacion_transferencia_id, unique: true,
      name: 'idx_reversion_liquidacion_transferencia_unica'
    add_index :reversiones_liquidaciones_transferencias, :request_key, unique: true,
      name: 'idx_reversion_liquidacion_transferencia_request_key'
    add_index :reversiones_liquidaciones_transferencias, :contabilizacion_automatica_id, unique: true,
      name: 'idx_reversion_liquidacion_transferencia_posting'
    add_check_constraint :reversiones_liquidaciones_transferencias,
      "length(trim(request_key)) > 0 AND length(trim(request_fingerprint)) > 0 AND length(trim(motivo)) > 0 AND length(trim(evidencia_reverso_bancario)) > 0",
      name: 'reversion_liquidacion_transferencia_audit_valido'
  end
end
