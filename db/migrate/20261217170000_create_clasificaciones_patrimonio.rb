class CreateClasificacionesPatrimonio < ActiveRecord::Migration[7.2]
  def change
    create_table :clasificaciones_patrimonio do |t|
      t.references :cuenta_contable, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.date :vigente_desde, null: false
      t.string :categoria, null: false
      t.text :motivo, null: false
      t.boolean :reinterpretacion_historica, null: false, default: false
      t.timestamps
      t.index [:cuenta_contable_id, :vigente_desde], unique: true, name: 'idx_clas_patrimonio_vigencia'
    end
  end
end
