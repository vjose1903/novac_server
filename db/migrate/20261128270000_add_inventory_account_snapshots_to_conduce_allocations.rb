class AddInventoryAccountSnapshotsToConduceAllocations < ActiveRecord::Migration[7.2]
  def change
    add_reference :asignaciones_conduces_facturas, :cuenta_contable_inventario,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }

    remove_check_constraint :asignaciones_conduces_facturas,
      name: 'asig_conduce_factura_modo_cogs_snapshot_consistente'
    add_check_constraint :asignaciones_conduces_facturas, <<~SQL.squish,
      (
        modo_cogs IS NULL AND valor_wac_asignado IS NULL AND cuenta_contable_contrapartida_id IS NULL AND
        cuenta_contable_inventario_id IS NULL AND
        (
          (valor_funcional_reclasificacion IS NULL AND cuenta_contable_transitoria_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL) OR
          (valor_funcional_reclasificacion > 0 AND cuenta_contable_transitoria_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL)
        )
      ) OR (
        modo_cogs = 'sin_contabilidad' AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0 AND
        valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion = 0 AND
        cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_inventario_id IS NULL AND
        cuenta_contable_transitoria_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL
      ) OR (
        modo_cogs = 'al_conducir' AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0 AND
        valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion > 0 AND
        cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL AND
        cuenta_contable_transitoria_id IS NULL AND
        (cuenta_contable_inventario_id IS NULL OR cuenta_contable_inventario_id = cuenta_contable_contrapartida_id)
      ) OR (
        modo_cogs = 'al_facturar_directo' AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0 AND
        valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion > 0 AND
        cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_inventario_id IS NOT NULL AND
        cuenta_contable_inventario_id = cuenta_contable_contrapartida_id AND
        cuenta_contable_costo_ventas_id IS NOT NULL AND cuenta_contable_transitoria_id IS NULL
      ) OR (
        modo_cogs = 'al_facturar_diferido' AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0 AND
        valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion > 0 AND
        cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_transitoria_id = cuenta_contable_contrapartida_id AND
        cuenta_contable_costo_ventas_id IS NOT NULL AND cuenta_contable_inventario_id IS NOT NULL AND
        cuenta_contable_inventario_id <> cuenta_contable_contrapartida_id
      )
    SQL
      name: 'asig_conduce_factura_modo_cogs_snapshot_consistente'

    remove_check_constraint :asignaciones_despachos_notas_credito,
      name: 'asig_nota_credito_snapshot_contable_consistente'
    add_check_constraint :asignaciones_despachos_notas_credito, <<~SQL.squish,
      (
        snapshot_contable_estado IS NULL AND asignacion_conduce_factura_id IS NULL AND modo_cogs IS NULL AND valor_wac_devuelto IS NULL AND
        valor_funcional_cogs_devuelto IS NULL AND cuenta_contable_contrapartida_id IS NULL AND
        cuenta_contable_costo_ventas_id IS NULL
      ) OR (
        snapshot_contable_estado = 'pendiente' AND modo_cogs IN ('al_conducir', 'al_facturar_diferido', 'al_facturar_directo') AND
        valor_wac_devuelto IS NULL AND valor_funcional_cogs_devuelto IS NULL AND
        cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL
      ) OR (
        snapshot_contable_estado = 'pendiente' AND modo_cogs = 'sin_contabilidad' AND
        valor_wac_devuelto IS NULL AND valor_funcional_cogs_devuelto IS NULL AND
        cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL
      ) OR (
        snapshot_contable_estado = 'capturado' AND modo_cogs IN ('al_conducir', 'al_facturar_diferido', 'al_facturar_directo') AND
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
