class AddInitialArticleStockPolicyToInventoryCosting < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_inventario_costeo, :existencia_inicial_articulo, :string
  end
end
