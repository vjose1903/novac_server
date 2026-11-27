class AddDevolucionesVentaToConfiguracionInventarioCosteo < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_inventario_costeo, :devoluciones_venta, :string
  end
end
