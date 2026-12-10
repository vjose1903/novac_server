class CreateAperturasEfectivoDivisas < ActiveRecord::Migration[7.2]
  def change
    create_table :aperturas_efectivo_divisas do |t|
      t.references :periodo_fiscal, null: false, foreign_key: { on_delete: :restrict }
      t.references :configuracion_flujo_efectivo, null: false,
        foreign_key: { to_table: :configuraciones_flujos_efectivos, on_delete: :restrict }
      t.string :estado, null: false, default: 'borrador'
      t.string :request_key, null: false
      t.string :approval_request_key
      t.references :user_creador, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.references :user_actualizador, foreign_key: { to_table: :users, on_delete: :restrict }
      t.references :user_aprobador, foreign_key: { to_table: :users, on_delete: :restrict }
      t.datetime :aprobada_at
      t.references :user_descartador, foreign_key: { to_table: :users, on_delete: :restrict }
      t.datetime :descartada_at
      t.string :discard_request_key
      t.string :motivo_descarte
      t.timestamps
    end

    add_index :aperturas_efectivo_divisas, :request_key, unique: true,
      name: 'idx_apertura_efectivo_divisa_request'
    add_index :aperturas_efectivo_divisas, :approval_request_key, unique: true,
      name: 'idx_apertura_efectivo_divisa_approval_request'
    add_index :aperturas_efectivo_divisas, :discard_request_key, unique: true,
      name: 'idx_apertura_efectivo_divisa_discard_request'
    add_index :aperturas_efectivo_divisas, :estado, unique: true,
      where: "estado = 'borrador'", name: 'idx_apertura_efectivo_divisa_un_borrador'
    add_index :aperturas_efectivo_divisas, :estado, unique: true,
      where: "estado = 'aprobada'", name: 'idx_apertura_efectivo_divisa_una_aprobada'
    add_check_constraint :aperturas_efectivo_divisas,
      "(estado = 'borrador' AND user_aprobador_id IS NULL AND aprobada_at IS NULL AND approval_request_key IS NULL AND user_descartador_id IS NULL AND descartada_at IS NULL AND discard_request_key IS NULL AND motivo_descarte IS NULL) OR (estado = 'aprobada' AND user_aprobador_id IS NOT NULL AND aprobada_at IS NOT NULL AND approval_request_key IS NOT NULL AND user_descartador_id IS NULL AND descartada_at IS NULL AND discard_request_key IS NULL AND motivo_descarte IS NULL) OR (estado = 'descartada' AND user_aprobador_id IS NULL AND aprobada_at IS NULL AND approval_request_key IS NULL AND user_descartador_id IS NOT NULL AND descartada_at IS NOT NULL AND discard_request_key IS NOT NULL AND length(trim(motivo_descarte)) > 0)",
      name: 'apertura_efectivo_divisa_estado_valido'

    create_table :apertura_efectivo_divisa_detalles do |t|
      t.references :apertura_efectivo_divisa, null: false,
        foreign_key: { to_table: :aperturas_efectivo_divisas, on_delete: :restrict }
      t.references :detalle_asiento_contable, null: false,
        foreign_key: { on_delete: :restrict }
      t.references :cuenta_contable, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.string :cuenta_codigo_snapshot, null: false
      t.string :cuenta_descripcion_snapshot, null: false
      t.date :fecha_gl_snapshot, null: false
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.string :divisa_codigo_snapshot, null: false
      t.decimal :unidades, precision: 30, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.date :fecha_tasa, null: false
      t.string :fuente_tasa, null: false
      t.decimal :importe_funcional, precision: 24, scale: 6, null: false
      t.datetime :liberada_at
      t.timestamps
    end

    add_index :apertura_efectivo_divisa_detalles, :detalle_asiento_contable_id,
      unique: true, where: 'liberada_at IS NULL', name: 'idx_apertura_efectivo_detalle_gl_unico'
    add_index :apertura_efectivo_divisa_detalles,
      %i[apertura_efectivo_divisa_id cuenta_contable_id divisa_id], unique: true,
      name: 'idx_apertura_efectivo_cuenta_divisa_unica'
    add_check_constraint :apertura_efectivo_divisa_detalles,
      "length(trim(divisa_codigo_snapshot)) > 0 AND unidades > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND fuente_tasa = 'manual'",
      name: 'apertura_efectivo_divisa_detalle_valido'
  end
end
