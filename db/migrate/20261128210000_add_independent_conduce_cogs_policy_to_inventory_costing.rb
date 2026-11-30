class AddIndependentConduceCogsPolicyToInventoryCosting < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_inventario_costeo, :cogs_conduce_independiente, :string
  end
end
