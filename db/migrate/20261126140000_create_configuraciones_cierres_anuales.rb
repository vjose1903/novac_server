class CreateConfiguracionesCierresAnuales < ActiveRecord::Migration[7.2]
  def change
    create_table :configuraciones_cierres_anuales do |t|
      t.string :singleton_key, null: false, default: 'principal'
      t.references :cuenta_puente, null: false, foreign_key: { to_table: :cuentas_contables }
      t.references :cuenta_acumulacion, null: false, foreign_key: { to_table: :cuentas_contables }
      t.string :alcance_cuentas_nominales, null: false
      t.references :user_actualizacion, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end

    add_index :configuraciones_cierres_anuales, :singleton_key, unique: true,
      name: 'idx_config_cierre_anual_singleton'

    create_table :cuentas_nominales_cierre_anual do |t|
      t.references :configuracion_cierre_anual, null: false, foreign_key: { to_table: :configuraciones_cierres_anuales }
      t.references :cuenta_contable, null: false, foreign_key: true
      t.timestamps
    end

    add_index :cuentas_nominales_cierre_anual,
      %i[configuracion_cierre_anual_id cuenta_contable_id], unique: true,
      name: 'idx_cuentas_nominales_cierre_anual_unique'
  end
end
