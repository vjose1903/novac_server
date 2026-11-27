class CreateProductionIngredientSnapshots < ActiveRecord::Migration[7.2]
  def change
    create_table :detalles_produccion_ingredientes do |t|
      t.references :detalle_produccion, null: false, foreign_key: true, index: { name: 'idx_det_prod_ing_detalle' }
      t.references :articulo, null: false, foreign_key: true
      t.decimal :cantidad_en_unidades, precision: 20, scale: 6, null: false
      t.string :medida, null: false
      t.timestamps
    end

    create_table :historico_produccion_ingredientes do |t|
      t.references :historico_produccion, null: false, foreign_key: true, index: { name: 'idx_hist_prod_ing_historico' }
      t.references :articulo, null: false, foreign_key: true
      t.decimal :cantidad_en_unidades, precision: 20, scale: 6, null: false
      t.string :medida, null: false
      t.timestamps
    end
  end
end
