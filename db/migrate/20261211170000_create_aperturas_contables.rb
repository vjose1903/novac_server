class CreateAperturasContables < ActiveRecord::Migration[7.2]
  def change
    create_table :aperturas_contables do |t|
      t.bigint :periodo_fiscal_id, null: false
      t.bigint :user_creador_id, null: false
      t.bigint :user_aprobador_id
      t.bigint :user_descartador_id
      t.string :estado, null: false, default: 'borrador'
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.string :snapshot_fingerprint, null: false
      t.string :approval_request_key
      t.string :discard_request_key
      t.string :motivo_descarte
      t.datetime :aprobada_at
      t.datetime :descartada_at
      t.timestamps
      t.index :request_key, unique: true, name: 'idx_apertura_contable_request'
      t.index :approval_request_key, unique: true, name: 'idx_apertura_contable_approval'
      t.index :discard_request_key, unique: true, name: 'idx_apertura_contable_discard'
      t.index :periodo_fiscal_id, unique: true, where: "estado IN ('borrador', 'aprobada')", name: 'idx_apertura_contable_activa'
      t.check_constraint "estado IN ('borrador', 'aprobada', 'descartada')", name: 'apertura_contable_estado'
    end
    add_foreign_key :aperturas_contables, :periodos_fiscales, column: :periodo_fiscal_id
    %i[user_creador_id user_aprobador_id user_descartador_id].each do |campo|
      add_foreign_key :aperturas_contables, :users, column: campo
    end

    create_table :apertura_contable_lineas do |t|
      t.bigint :apertura_contable_id, null: false
      t.bigint :detalle_asiento_contable_id, null: false
      t.jsonb :snapshot, null: false
      t.timestamps
      t.index %i[apertura_contable_id detalle_asiento_contable_id], unique: true, name: 'idx_apertura_contable_linea_unica'
      t.index :detalle_asiento_contable_id, name: 'idx_apertura_contable_gl'
    end
    add_foreign_key :apertura_contable_lineas, :aperturas_contables, column: :apertura_contable_id
    add_foreign_key :apertura_contable_lineas, :detalles_asientos_contables, column: :detalle_asiento_contable_id
  end
end
