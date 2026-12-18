class AddCargosIndirectosCompra < ActiveRecord::Migration[7.2]
  def change
    add_column :cabecera_facturas, :cargos_indirectos_politica_snapshot, :string
    add_column :cabecera_facturas, :base_prorrateo_snapshot, :string
    add_column :cabecera_facturas, :itbis_recuperable_compra_snapshot, :string
    add_column :cabecera_facturas, :cargo_indirecto_total_divisa, :decimal, precision: 20, scale: 6
    add_column :detalle_facturas, :es_cargo_indirecto, :boolean, default: false, null: false
    add_column :detalle_facturas, :cargo_indirecto_asignado_divisa, :decimal, precision: 20, scale: 6
    add_check_constraint :cabecera_facturas, 'cargo_indirecto_total_divisa IS NULL OR cargo_indirecto_total_divisa >= 0', name: 'cabecera_cargo_indirecto_no_negativo'
    add_check_constraint :detalle_facturas, 'cargo_indirecto_asignado_divisa IS NULL OR cargo_indirecto_asignado_divisa >= 0', name: 'detalle_cargo_indirecto_no_negativo'
  end
end
