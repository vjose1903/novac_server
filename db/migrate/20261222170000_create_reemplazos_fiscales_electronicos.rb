class CreateReemplazosFiscalesElectronicos < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_reemplazos_fiscales do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :tratamiento, null: false
      t.string :motivo, null: false, limit: 1000
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :configuraciones_reemplazos_fiscales, :version, unique: true, name: 'idx_cfg_reemplazo_version'
    add_index :configuraciones_reemplazos_fiscales, :vigente_desde, unique: true, name: 'idx_cfg_reemplazo_vigencia'
    create_table :reemplazos_fiscales_electronicos do |t|
      t.references :factura_origen, null: false, foreign_key: { to_table: :cabecera_facturas }
      t.references :factura_fiscal, null: false, foreign_key: { to_table: :cabecera_facturas }, index: { unique: true }
      t.references :configuracion_reemplazo_fiscal, null: false, foreign_key: { to_table: :configuraciones_reemplazos_fiscales }, index: { name: 'idx_reemplazo_config' }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :clave, null: false, limit: 128
      t.string :motivo, null: false, limit: 1000
      t.date :fecha_contable, null: false
      t.string :estado, null: false
      t.string :huella, null: false
      t.jsonb :snapshot, null: false
      t.datetime :resuelto_at
      t.string :ultimo_error
      t.timestamps
    end
    add_index :reemplazos_fiscales_electronicos, :clave, unique: true
    add_index :reemplazos_fiscales_electronicos, :factura_origen_id, unique: true,
      where: "estado IN ('pendiente', 'aplicado')", name: 'idx_reemplazo_origen_vigente'
    create_table :reconsultas_reemplazos_fiscales do |t|
      t.references :reemplazo_fiscal_electronico, null: false, foreign_key: { to_table: :reemplazos_fiscales_electronicos }, index: { name: 'idx_reconsulta_reemplazo' }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :clave, null: false, limit: 128
      t.string :motivo, null: false, limit: 1000
      t.string :encf, null: false
      t.timestamps
    end
    add_index :reconsultas_reemplazos_fiscales, :clave, unique: true, name: 'idx_reconsulta_reemplazo_clave'
  end
end
