class AddCostosProduccion < ActiveRecord::Migration[7.2]
  def change
    add_column :detalles_produccion, :costo_conversion_funcional, :decimal, precision: 24, scale: 8
    add_column :detalles_produccion, :tratamiento_desperdicio, :string, limit: 20
    add_column :detalles_produccion_ingredientes, :cantidad_desperdicio, :decimal, precision: 20, scale: 6
    add_column :detalles_produccion_ingredientes, :valor_desperdicio_funcional, :decimal, precision: 24, scale: 8
  end
end
