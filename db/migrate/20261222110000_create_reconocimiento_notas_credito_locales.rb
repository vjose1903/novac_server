class CreateReconocimientoNotasCreditoLocales < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_reconocimiento_notas_credito do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :reconocimiento, null: false
      t.string :fecha_contable, null: false
      t.string :inventario, null: false
      t.string :motivo, limit: 1000, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :configuraciones_reconocimiento_notas_credito, :version, unique: true, name: 'idx_cfg_nota_elec_version'
    add_index :configuraciones_reconocimiento_notas_credito, :vigente_desde, unique: true, name: 'idx_cfg_nota_elec_vigencia'

    create_table :reservas_notas_credito_electronicas_locales do |t|
      t.references :nota, null: false, foreign_key: true, index: { unique: true, name: 'idx_res_nota_elec_nota' }
      t.references :cabecera_factura, null: false, foreign_key: true, index: { name: 'idx_res_nota_elec_factura' }
      t.references :configuracion_reconocimiento_nota_credito, null: false,
        index: { name: 'idx_res_nota_elec_config' }, foreign_key: { to_table: :configuraciones_reconocimiento_notas_credito, name: 'fk_res_nota_elec_config' }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.date :fecha_contable, null: false
      t.string :estado, null: false
      t.jsonb :snapshot, null: false, default: {}
      t.string :huella, null: false
      t.datetime :resuelto_at
      t.timestamps
    end
    add_index :reservas_notas_credito_electronicas_locales, [:estado, :fecha_contable], name: 'idx_res_nota_elec_estado_fecha'
  end
end
