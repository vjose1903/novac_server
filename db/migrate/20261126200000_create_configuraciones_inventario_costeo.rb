class CreateConfiguracionesInventarioCosteo < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_inventario_costeo do |t|
      t.string :singleton_key, null: false, default: 'principal'
      t.string :itbis_recuperable
      t.string :cargos_indirectos
      t.string :base_prorrateo
      t.string :devoluciones_compra
      t.string :compras_retroactivas
      t.string :inventario_negativo
      t.references :user_actualizacion, foreign_key: { to_table: :users }
      t.integer :revision, null: false, default: 1
      t.timestamps
    end

    add_index :configuraciones_inventario_costeo, :singleton_key, unique: true,
      name: 'idx_config_inventario_costeo_singleton'
  end
end
