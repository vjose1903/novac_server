class CreateImportacionesExtractosBancarios < ActiveRecord::Migration[7.2]
  def change
    create_table :importaciones_extractos_bancarios do |t|
      t.references :conciliacion_bancaria, null: false, foreign_key: { to_table: :conciliaciones_bancarias }, index: false
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.string :request_key, null: false
      t.string :huella, null: false
      t.text :archivo_csv, null: false
      t.jsonb :partida_ids, null: false, default: []
      t.timestamps
    end
    add_index :importaciones_extractos_bancarios, [:conciliacion_bancaria_id, :request_key], unique: true, name: 'idx_import_extracto_clave'
  end
end
