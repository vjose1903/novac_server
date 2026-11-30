class AddCogsAccountSnapshotsToInventoryShortfalls < ActiveRecord::Migration[7.2]
  def change
    add_column :faltantes_inventario_valorizados, :contabilidad_habilitada_snapshot, :boolean
    add_reference :faltantes_inventario_valorizados, :cuenta_contable_costo_ventas,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
    add_reference :faltantes_inventario_valorizados, :cuenta_contable_costo_ventas_control,
      foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
    add_reference :faltantes_inventario_valorizados, :entidad_cuenta_contable_costo_ventas,
      foreign_key: { to_table: :entidad_cuentas_contables, on_delete: :restrict }
    add_reference :faltantes_inventario_valorizados, :configuracion_entidad_cuenta_costo_ventas,
      foreign_key: { to_table: :configuraciones_entidades_cuentas, on_delete: :restrict }
    add_reference :faltantes_inventario_valorizados, :plantilla_costo_ventas,
      foreign_key: { to_table: :plantillas_asientos_automaticos, on_delete: :restrict }
    add_reference :faltantes_inventario_valorizados, :linea_plantilla_costo_ventas,
      foreign_key: { to_table: :lineas_plantillas_asientos_automaticos, on_delete: :restrict }
    add_column :faltantes_inventario_valorizados, :agrupacion_costo_ventas_snapshot, :string
    add_column :faltantes_inventario_valorizados, :cuenta_comun_costo_ventas_snapshot, :boolean
    add_column :faltantes_inventario_valorizados, :cuenta_costo_ventas_origen_type_snapshot, :string
    add_column :faltantes_inventario_valorizados, :cuenta_costo_ventas_origen_id_snapshot, :bigint
    add_column :faltantes_inventario_valorizados, :cuenta_costo_ventas_categoria_type_snapshot, :string
    add_column :faltantes_inventario_valorizados, :cuenta_costo_ventas_categoria_id_snapshot, :bigint
    add_column :faltantes_inventario_valorizados, :configuracion_entidad_cuenta_key_snapshot, :string
    add_column :faltantes_inventario_valorizados, :plantilla_costo_ventas_key_snapshot, :string
    add_column :faltantes_inventario_valorizados, :plantilla_costo_ventas_version_snapshot, :integer

    add_check_constraint :faltantes_inventario_valorizados, <<~SQL.squish,
      (contabilidad_habilitada_snapshot = FALSE AND
        cuenta_contable_costo_ventas_id IS NULL AND cuenta_contable_costo_ventas_control_id IS NULL AND
        entidad_cuenta_contable_costo_ventas_id IS NULL AND configuracion_entidad_cuenta_costo_ventas_id IS NULL AND
        plantilla_costo_ventas_id IS NULL AND linea_plantilla_costo_ventas_id IS NULL AND
        agrupacion_costo_ventas_snapshot IS NULL AND cuenta_comun_costo_ventas_snapshot IS NULL AND
        cuenta_costo_ventas_origen_type_snapshot IS NULL AND cuenta_costo_ventas_origen_id_snapshot IS NULL AND
        cuenta_costo_ventas_categoria_type_snapshot IS NULL AND cuenta_costo_ventas_categoria_id_snapshot IS NULL AND
        configuracion_entidad_cuenta_key_snapshot IS NULL AND plantilla_costo_ventas_key_snapshot IS NULL AND
        plantilla_costo_ventas_version_snapshot IS NULL) OR
      (contabilidad_habilitada_snapshot = TRUE AND
        cuenta_contable_costo_ventas_id IS NOT NULL AND cuenta_contable_costo_ventas_control_id IS NOT NULL AND
        entidad_cuenta_contable_costo_ventas_id IS NOT NULL AND configuracion_entidad_cuenta_costo_ventas_id IS NOT NULL AND
        plantilla_costo_ventas_id IS NOT NULL AND linea_plantilla_costo_ventas_id IS NOT NULL AND
        agrupacion_costo_ventas_snapshot IN ('individual', 'categoria', 'sub_categoria') AND
        cuenta_comun_costo_ventas_snapshot IS NOT NULL AND cuenta_costo_ventas_origen_type_snapshot = 'Articulo' AND
        cuenta_costo_ventas_origen_id_snapshot = articulo_id AND configuracion_entidad_cuenta_key_snapshot = 'costo_ventas' AND
        plantilla_costo_ventas_key_snapshot = 'factura_venta_costo_ventas' AND plantilla_costo_ventas_version_snapshot > 0 AND
        ((agrupacion_costo_ventas_snapshot = 'individual' AND cuenta_costo_ventas_categoria_type_snapshot IS NULL AND
          cuenta_costo_ventas_categoria_id_snapshot IS NULL) OR
         (agrupacion_costo_ventas_snapshot IN ('categoria', 'sub_categoria') AND
          cuenta_costo_ventas_categoria_type_snapshot IS NOT NULL AND cuenta_costo_ventas_categoria_id_snapshot IS NOT NULL) AND
        ((agrupacion_costo_ventas_snapshot = 'categoria' AND cuenta_costo_ventas_categoria_type_snapshot = 'TipoArticulo') OR
         (agrupacion_costo_ventas_snapshot = 'sub_categoria' AND cuenta_costo_ventas_categoria_type_snapshot = 'SubTipoArticulo')))
    SQL
      name: 'faltante_cogs_account_snapshot_consistente'
  end
end
