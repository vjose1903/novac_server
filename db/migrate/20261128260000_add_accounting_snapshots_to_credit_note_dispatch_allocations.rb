class AddAccountingSnapshotsToCreditNoteDispatchAllocations < ActiveRecord::Migration[7.2]
  def change
    add_reference :asignaciones_despachos_notas_credito, :asignacion_conduce_factura,
      foreign_key: { to_table: :asignaciones_conduces_facturas, on_delete: :restrict }
    add_column :asignaciones_despachos_notas_credito, :modo_cogs, :string
    add_column :asignaciones_despachos_notas_credito, :snapshot_contable_estado, :string
    add_column :asignaciones_despachos_notas_credito, :valor_wac_devuelto, :decimal, precision: 24, scale: 8
    add_column :asignaciones_despachos_notas_credito, :valor_funcional_cogs_devuelto, :decimal, precision: 20, scale: 6
    add_reference :asignaciones_despachos_notas_credito, :cuenta_contable_contrapartida,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
    add_reference :asignaciones_despachos_notas_credito, :cuenta_contable_costo_ventas,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }

    add_check_constraint :asignaciones_despachos_notas_credito, <<~SQL.squish,
      (
        snapshot_contable_estado IS NULL AND asignacion_conduce_factura_id IS NULL AND modo_cogs IS NULL AND valor_wac_devuelto IS NULL AND
        valor_funcional_cogs_devuelto IS NULL AND cuenta_contable_contrapartida_id IS NULL AND
        cuenta_contable_costo_ventas_id IS NULL
      ) OR (
        snapshot_contable_estado = 'pendiente' AND modo_cogs IN ('al_conducir', 'sin_contabilidad') AND
        valor_wac_devuelto IS NULL AND valor_funcional_cogs_devuelto IS NULL AND
        ((modo_cogs = 'al_conducir' AND cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL) OR
         (modo_cogs = 'sin_contabilidad' AND cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL))
      ) OR (
        snapshot_contable_estado = 'capturado' AND modo_cogs = 'al_conducir' AND
        valor_wac_devuelto > 0 AND valor_funcional_cogs_devuelto > 0 AND
        cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL
      ) OR (
        snapshot_contable_estado = 'capturado' AND modo_cogs = 'sin_contabilidad' AND
        valor_wac_devuelto > 0 AND valor_funcional_cogs_devuelto = 0 AND
        cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL
      )
    SQL
      name: 'asig_nota_credito_snapshot_contable_consistente'
  end
end
