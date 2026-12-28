class CreateConversionesInformativas < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_conversiones_informativas do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :tratamiento, null: false
      t.string :motivo, limit: 1000, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :configuraciones_conversiones_informativas, :version, unique: true, name: 'idx_cfg_conversion_info_version'
    add_index :configuraciones_conversiones_informativas, :vigente_desde, unique: true, name: 'idx_cfg_conversion_info_vigencia'
    create_table :conversiones_informativas do |t|
      t.references :origen, null: false, foreign_key: { to_table: :cabecera_facturas }, index: { unique: true }
      t.references :destino, null: false, foreign_key: { to_table: :cabecera_facturas }, index: { unique: true }
      t.references :configuracion_conversion_informativa, null: false, foreign_key: { to_table: :configuraciones_conversiones_informativas }, index: { name: 'idx_conversion_info_config' }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.jsonb :snapshot, null: false
      t.string :huella, null: false
      t.timestamps
    end
  end
end
