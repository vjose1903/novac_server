class AddFormaPagoToDetallesAsientosContables < ActiveRecord::Migration[7.2]
  def change
    add_column :detalles_asientos_contables, :forma_pago, :string
  end
end
