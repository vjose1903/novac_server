class CreateAjustesExistenciaIniciales < ActiveRecord::Migration[7.2]
  def change
    create_table :ajustes_existencia_iniciales do |t|
      t.references :articulo, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.decimal :cantidad_base, precision: 30, scale: 12, null: false
      t.decimal :costo_unitario_funcional, precision: 24, scale: 10, null: false
      t.decimal :valor_funcional, precision: 24, scale: 8, null: false
      t.decimal :existencia_snapshot, precision: 30, scale: 12, null: false
      t.datetime :articulo_updated_at_snapshot, null: false
      t.text :motivo, null: false
      t.string :estado, null: false, default: 'borrador'
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.string :approval_request_key
      t.datetime :aprobada_at
      t.references :user_creador, null: false, foreign_key: { to_table: :users }
      t.references :user_actualizador, foreign_key: { to_table: :users }
      t.references :user_aprobador, foreign_key: { to_table: :users }
      t.timestamps
    end

    add_index :ajustes_existencia_iniciales, :request_key, unique: true,
      name: 'idx_ajustes_existencia_iniciales_request_key'
    add_index :ajustes_existencia_iniciales, :request_fingerprint,
      name: 'idx_ajustes_existencia_iniciales_fingerprint'
    add_index :ajustes_existencia_iniciales, :approval_request_key, unique: true,
      name: 'idx_ajustes_existencia_iniciales_approval_key'
    add_index :ajustes_existencia_iniciales, [:estado, :fecha_efectiva],
      name: 'idx_ajustes_existencia_iniciales_estado_fecha'
  end
end
