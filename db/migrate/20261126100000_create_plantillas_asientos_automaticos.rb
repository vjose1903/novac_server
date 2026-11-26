class CreatePlantillasAsientosAutomaticos < ActiveRecord::Migration[7.2]
  def change
    create_table :plantillas_asientos_automaticos do |t|
      t.string :key, null: false
      t.string :nombre, null: false
      t.text :descripcion
      t.integer :version, null: false, default: 1
      t.date :vigente_desde, null: false
      t.date :vigente_hasta
      t.boolean :estado, null: false, default: false
      t.datetime :publicada_at
      t.timestamps
    end

    add_index :plantillas_asientos_automaticos, [:key, :version], unique: true,
      name: 'idx_plantillas_asientos_auto_key_version'
    add_index :plantillas_asientos_automaticos, [:key, :estado, :vigente_desde],
      name: 'idx_plantillas_asientos_auto_vigencia'

    create_table :lineas_plantillas_asientos_automaticos do |t|
      t.references :plantilla_asiento_automatico, null: false,
        foreign_key: { to_table: :plantillas_asientos_automaticos }
      t.integer :orden, null: false
      t.string :concepto, null: false
      t.string :lado, null: false
      t.string :importe_key, null: false
      t.string :selector_tipo, null: false
      t.string :selector_entidad
      t.string :selector_key
      t.references :cuenta_contable, foreign_key: true
      t.references :configuracion_entidad_cuenta, foreign_key: true
      t.timestamps
    end

    add_index :lineas_plantillas_asientos_automaticos,
      [:plantilla_asiento_automatico_id, :orden], unique: true,
      name: 'idx_lineas_plantillas_asientos_auto_orden'
  end
end
