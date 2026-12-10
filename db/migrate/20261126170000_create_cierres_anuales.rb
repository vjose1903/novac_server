class CreateCierresAnuales < ActiveRecord::Migration[7.2]
  def change
    create_table :cierres_anuales do |t|
      t.references :periodo_fiscal, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.references :reversa_de, foreign_key: { to_table: :cierres_anuales }
      t.integer :generacion, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.string :accion, null: false
      t.string :estado, null: false
      t.text :motivo, null: false
      t.jsonb :configuracion_snapshot, null: false, default: {}
      t.date :fecha_aplicacion, null: false
      t.timestamps
    end

    add_index :cierres_anuales, [:periodo_fiscal_id, :generacion], unique: true, name: 'idx_cierres_anuales_periodo_generacion'
    add_index :cierres_anuales, [:periodo_fiscal_id, :request_key], unique: true, name: 'idx_cierres_anuales_periodo_request_key'
    add_index :cierres_anuales, :request_fingerprint

    add_reference :cabezas_asientos_contables, :cierre_anual, foreign_key: { to_table: :cierres_anuales }
    add_column :cabezas_asientos_contables, :operacion_cierre_anual, :string
    add_index :cabezas_asientos_contables, [:cierre_anual_id, :operacion_cierre_anual], name: 'idx_asientos_cierre_anual_operacion'
  end
end
