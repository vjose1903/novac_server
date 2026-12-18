class AllowPurchaseCashInventoryPostingSource < ActiveRecord::Migration[7.2]
  CONSTRAINT = 'fuente_asiento_inv_compra_template_valida'.freeze

  def up
    remove_check_constraint :fuentes_asiento_inventario_compras, name: CONSTRAINT
    add_check_constraint :fuentes_asiento_inventario_compras,
      "plantilla_key IN ('factura_compra', 'factura_compra_contado', 'factura_compra_contado_efectivo', 'factura_compra_credito_extranjera') AND plantilla_version > 0 AND revision = 1",
      name: CONSTRAINT
  end

  def down
    remove_check_constraint :fuentes_asiento_inventario_compras, name: CONSTRAINT
    add_check_constraint :fuentes_asiento_inventario_compras,
      "plantilla_key IN ('factura_compra', 'factura_compra_contado_efectivo', 'factura_compra_credito_extranjera') AND plantilla_version > 0 AND revision = 1",
      name: CONSTRAINT
  end
end
