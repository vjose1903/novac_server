class AddDeferredCostSnapshotsToConduceInvoiceAllocations < ActiveRecord::Migration[7.2]
  def change
    add_column :asignaciones_conduces_facturas, :valor_funcional_reclasificacion,
      :decimal, precision: 20, scale: 6
    add_reference :asignaciones_conduces_facturas, :cuenta_contable_transitoria,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
    add_reference :asignaciones_conduces_facturas, :cuenta_contable_costo_ventas,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }

    add_check_constraint :asignaciones_conduces_facturas,
      <<~SQL.squish,
        (valor_funcional_reclasificacion IS NULL AND cuenta_contable_transitoria_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL)
        OR
        (valor_funcional_reclasificacion > 0 AND cuenta_contable_transitoria_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL)
      SQL
      name: 'asig_conduce_factura_snapshot_reclasificacion_completo'
  end
end
