class CreateReconocimientosElectronicos < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_reconocimiento_electronico do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :reconocimiento, null: false
      t.string :fecha_contable, null: false
      t.string :inventario, null: false
      t.string :motivo, null: false, limit: 1000
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :configuraciones_reconocimiento_electronico, :version, unique: true, name: 'idx_recon_electronico_version'
    add_index :configuraciones_reconocimiento_electronico, :vigente_desde, unique: true, name: 'idx_recon_electronico_vigencia'

    create_table :reconocimientos_ventas_electronicas do |t|
      t.references :cabecera_factura, null: false, foreign_key: true, index: { unique: true, name: 'idx_recon_venta_factura' }
      t.references :configuracion_reconocimiento_electronico, null: false,
        index: { name: 'idx_recon_venta_config' }, foreign_key: { to_table: :configuraciones_reconocimiento_electronico, name: 'fk_recon_venta_config' }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.date :fecha_contable, null: false
      t.string :estado, null: false
      t.string :huella, null: false
      t.jsonb :snapshot, null: false, default: {}
      t.datetime :resuelto_at
      t.string :ultimo_error
      t.timestamps
    end
    add_index :reconocimientos_ventas_electronicas, [:estado, :fecha_contable], name: 'idx_recon_ventas_estado_fecha'

    create_table :reconsultas_reconocimiento_electronico do |t|
      t.references :reconocimiento_venta_electronica, null: false, index: { name: 'idx_reconsulta_recon_venta' },
        foreign_key: { to_table: :reconocimientos_ventas_electronicas, name: 'fk_reconsulta_recon_venta' }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :clave, null: false, limit: 128
      t.string :motivo, null: false, limit: 1000
      t.string :estado_fiscal_previo, null: false
      t.string :encf, null: false
      t.timestamps
    end
    add_index :reconsultas_reconocimiento_electronico, :clave, unique: true, name: 'idx_reconsulta_recon_clave'
  end
end
