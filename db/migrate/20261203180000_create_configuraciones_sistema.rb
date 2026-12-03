class CreateConfiguracionesSistema < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_sistema do |t|
      t.string :singleton_key, null: false, default: 'principal'
      t.string :firebase_empresa_id, null: false
      t.boolean :has_contabilidad
      t.string :firebase_revision
      t.datetime :firebase_synchronized_at

      t.timestamps
    end

    add_index :configuraciones_sistema, :singleton_key,
      unique: true, name: 'idx_configuracion_sistema_singleton'
  end
end
