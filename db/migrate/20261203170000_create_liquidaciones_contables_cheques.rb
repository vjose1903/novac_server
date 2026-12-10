class CreateLiquidacionesContablesCheques < ActiveRecord::Migration[7.2]
  def change
    create_table :liquidaciones_contables_cheques do |t|
      t.references :cheque, null: false, foreign_key: { on_delete: :restrict }
      t.references :pago_factura, null: false, foreign_key: { on_delete: :restrict }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.date :fecha_liquidacion, null: false
      t.decimal :monto_funcional, precision: 20, scale: 6, null: false
      t.string :evidencia_bancaria, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false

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

      t.boolean :cuenta_comun_transito, null: false, default: false
      t.string :tercero_transito_type
      t.bigint :tercero_transito_id
      t.string :entidad_transito_type
      t.bigint :entidad_transito_id
      t.string :rol_transito

      t.references :contabilizacion_original, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :asiento_original, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.string :plantilla_pago_key, null: false
      t.integer :plantilla_pago_version, null: false
      t.string :plantilla_liquidacion_key, null: false
      t.integer :plantilla_liquidacion_version, null: false
      t.references :contabilizacion_automatica, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.timestamps
    end

    add_index :liquidaciones_contables_cheques, :cheque_id, unique: true,
      name: 'idx_liquidacion_contable_cheque_unica'
    add_index :liquidaciones_contables_cheques, :request_key, unique: true,
      name: 'idx_liquidacion_contable_cheque_request_key'
    add_index :liquidaciones_contables_cheques, :contabilizacion_automatica_id, unique: true,
      name: 'idx_liquidacion_contable_cheque_posting'
    add_check_constraint :liquidaciones_contables_cheques,
      "monto_funcional > 0 AND length(trim(evidencia_bancaria)) > 0 AND length(trim(request_key)) > 0 AND length(trim(request_fingerprint)) > 0 AND plantilla_pago_version > 0 AND length(trim(plantilla_liquidacion_key)) > 0 AND plantilla_liquidacion_version > 0 AND ((tercero_transito_type IS NULL) = (tercero_transito_id IS NULL)) AND ((entidad_transito_type IS NULL) = (entidad_transito_id IS NULL))",
      name: 'liquidacion_contable_cheque_snapshot_valido'

    create_table :reversiones_liquidaciones_contables_cheques do |t|
      t.references :liquidacion_contable_cheque, null: false,
        foreign_key: { to_table: :liquidaciones_contables_cheques, on_delete: :restrict }
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.string :motivo, null: false
      t.string :evidencia_reverso_bancario, null: false
      t.date :fecha_efectiva, null: false
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.references :contabilizacion_automatica, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas, on_delete: :restrict }
      t.references :cabeza_asiento_contable, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables, on_delete: :restrict }
      t.timestamps
    end

    add_index :reversiones_liquidaciones_contables_cheques, :liquidacion_contable_cheque_id,
      unique: true, name: 'idx_reversion_liquidacion_cheque_unica'
    add_index :reversiones_liquidaciones_contables_cheques, :request_key,
      unique: true, name: 'idx_reversion_liquidacion_cheque_request_key'
    add_index :reversiones_liquidaciones_contables_cheques, :contabilizacion_automatica_id,
      unique: true, name: 'idx_reversion_liquidacion_cheque_posting'
    add_check_constraint :reversiones_liquidaciones_contables_cheques,
      "length(trim(request_key)) > 0 AND length(trim(request_fingerprint)) > 0 AND length(trim(motivo)) > 0 AND length(trim(evidencia_reverso_bancario)) > 0",
      name: 'reversion_liquidacion_cheque_audit_valido'
  end
end
