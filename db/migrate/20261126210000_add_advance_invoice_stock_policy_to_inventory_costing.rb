class AddAdvanceInvoiceStockPolicyToInventoryCosting < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_inventario_costeo, :evento_salida_factura_adelantada, :string
  end
end
