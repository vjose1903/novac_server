class AddRolContableToDetallesAsientosContables < ActiveRecord::Migration[7.2]
  def change
    add_column :detalles_asientos_contables, :rol_contable, :string
  end
end
