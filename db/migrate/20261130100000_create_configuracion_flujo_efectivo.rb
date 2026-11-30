class CreateConfiguracionFlujoEfectivo < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_flujos_efectivos do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :motivo, null: false
      t.references :user_creacion, null: false,
        foreign_key: { to_table: :users, on_delete: :restrict }
      t.datetime :publicada_at, null: false
      t.timestamps
    end

    add_index :configuraciones_flujos_efectivos, :version, unique: true,
      name: 'idx_config_flujo_efectivo_version'
    add_index :configuraciones_flujos_efectivos, :vigente_desde, unique: true,
      name: 'idx_config_flujo_efectivo_vigencia'
    add_check_constraint :configuraciones_flujos_efectivos,
      "version > 0 AND length(trim(motivo)) > 0",
      name: 'config_flujo_efectivo_version_motivo_validos'

    create_table :cuentas_efectivo_configuradas do |t|
      t.references :configuracion_flujo_efectivo, null: false,
        foreign_key: { to_table: :configuraciones_flujos_efectivos, on_delete: :restrict }
      t.references :cuenta_contable, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.string :clasificacion, null: false
      t.boolean :restringida, null: false
      t.timestamps
    end

    add_index :cuentas_efectivo_configuradas,
      [:configuracion_flujo_efectivo_id, :cuenta_contable_id], unique: true,
      name: 'idx_cuentas_efectivo_config_unicas'
    add_check_constraint :cuentas_efectivo_configuradas,
      "clasificacion IN ('efectivo', 'equivalente')",
      name: 'cuenta_efectivo_clasificacion_valida'
  end
end
