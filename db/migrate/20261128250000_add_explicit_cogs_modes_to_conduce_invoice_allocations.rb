class AddExplicitCogsModesToConduceInvoiceAllocations < ActiveRecord::Migration[7.2]
  def change
    add_column :asignaciones_conduces_facturas, :modo_cogs, :string
    add_column :asignaciones_conduces_facturas, :valor_wac_asignado, :decimal, precision: 24, scale: 8
    add_reference :asignaciones_conduces_facturas, :cuenta_contable_contrapartida,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }

    remove_check_constraint :asignaciones_conduces_facturas,
      name: 'asig_conduce_factura_snapshot_reclasificacion_completo'

    add_check_constraint :asignaciones_conduces_facturas, <<~SQL.squish,
      (
        modo_cogs IS NULL AND valor_wac_asignado IS NULL AND cuenta_contable_contrapartida_id IS NULL AND
        (
          (valor_funcional_reclasificacion IS NULL AND cuenta_contable_transitoria_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL) OR
          (valor_funcional_reclasificacion > 0 AND cuenta_contable_transitoria_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL)
        )
      ) OR (
        modo_cogs = 'sin_contabilidad' AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0 AND
        valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion = 0 AND cuenta_contable_contrapartida_id IS NULL AND
        cuenta_contable_transitoria_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL
      ) OR (
        modo_cogs IN ('al_conducir', 'al_facturar_directo') AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0 AND
        valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion > 0 AND cuenta_contable_contrapartida_id IS NOT NULL AND
        cuenta_contable_costo_ventas_id IS NOT NULL AND cuenta_contable_transitoria_id IS NULL
      ) OR (
        modo_cogs = 'al_facturar_diferido' AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0 AND
        valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion > 0 AND cuenta_contable_contrapartida_id IS NOT NULL AND
        cuenta_contable_transitoria_id = cuenta_contable_contrapartida_id AND
        cuenta_contable_costo_ventas_id IS NOT NULL
      )
    SQL
      name: 'asig_conduce_factura_modo_cogs_snapshot_consistente'
  end
end
