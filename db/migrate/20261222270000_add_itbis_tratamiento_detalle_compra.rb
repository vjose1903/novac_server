class AddItbisTratamientoDetalleCompra < ActiveRecord::Migration[7.2]
  def change
    add_column :detalle_facturas, :itbis_tratamiento_snapshot, :string
    add_check_constraint :detalle_facturas,
      "itbis_tratamiento_snapshot IS NULL OR itbis_tratamiento_snapshot IN ('separar_credito_fiscal', 'incluir_en_costo')",
      name: 'detalle_factura_itbis_tratamiento_valido'
  end
end
