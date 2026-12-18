class AddCargoSnapshotNotaCreditoCompra < ActiveRecord::Migration[7.2]
  def change
    add_column :detalles_notas_credito_compras, :cargo_indirecto_origen_divisa_snapshot, :decimal, precision: 20, scale: 6
    add_check_constraint :detalles_notas_credito_compras,
      'cargo_indirecto_origen_divisa_snapshot IS NULL OR cargo_indirecto_origen_divisa_snapshot >= 0',
      name: 'chk_nota_compra_cargo_origen_no_negativo'
  end
end
