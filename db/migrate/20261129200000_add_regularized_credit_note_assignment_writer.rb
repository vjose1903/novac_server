class AddRegularizedCreditNoteAssignmentWriter < ActiveRecord::Migration[7.2]
  OLD_SNAPSHOT_CHECK = <<~SQL.squish.freeze
    cantidad_base > 0 AND valor_wac_snapshot >= 0 AND valor_funcional_cogs_snapshot >= 0 AND
    ((tipo = 'asignacion' AND reversa_de_id IS NULL) OR (tipo = 'reversa' AND reversa_de_id IS NOT NULL)) AND
    ((segmento = 'pendiente_no_entregado' AND asignacion_regularizacion_faltante_id IS NULL AND
      movimiento_fisico_id IS NULL AND movimiento_wac_id IS NULL AND valor_wac_snapshot = 0 AND
      valor_funcional_cogs_snapshot = 0 AND cuenta_contable_inventario_id IS NULL AND
      cuenta_contable_costo_ventas_id IS NULL) OR
     (segmento = 'cubierto_wac' AND asignacion_regularizacion_faltante_id IS NULL AND
      movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND valor_wac_snapshot > 0) OR
     (segmento = 'regularizado' AND asignacion_regularizacion_faltante_id IS NOT NULL AND
      movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND valor_wac_snapshot > 0))
  SQL

  def up
    add_column :asignaciones_faltantes_notas_credito, :estado, :string
    add_column :asignaciones_faltantes_notas_credito, :costo_unitario_wac_snapshot,
      :decimal, precision: 29, scale: 27
    add_column :asignaciones_faltantes_notas_credito, :cuenta_comun_inventario_snapshot, :boolean
    add_column :asignaciones_faltantes_notas_credito, :entidad_type_inventario_snapshot, :string
    add_column :asignaciones_faltantes_notas_credito, :entidad_id_inventario_snapshot, :bigint
    add_column :asignaciones_faltantes_notas_credito, :cuenta_comun_cogs_snapshot, :boolean
    add_column :asignaciones_faltantes_notas_credito, :entidad_type_cogs_snapshot, :string
    add_column :asignaciones_faltantes_notas_credito, :entidad_id_cogs_snapshot, :bigint
    execute "UPDATE asignaciones_faltantes_notas_credito SET estado = 'sellada'"
    change_column_null :asignaciones_faltantes_notas_credito, :estado, false
    add_check_constraint :asignaciones_faltantes_notas_credito, "estado IN ('pendiente', 'sellada')",
      name: 'asig_faltante_nc_estado_valido'
    add_check_constraint :asignaciones_faltantes_notas_credito, <<~SQL.squish,
      ((cuenta_comun_inventario_snapshot IS NULL AND entidad_type_inventario_snapshot IS NULL AND entidad_id_inventario_snapshot IS NULL) OR
       (cuenta_comun_inventario_snapshot IN (TRUE, FALSE) AND
        ((entidad_type_inventario_snapshot IS NULL AND entidad_id_inventario_snapshot IS NULL) OR
         (entidad_type_inventario_snapshot IS NOT NULL AND entidad_id_inventario_snapshot IS NOT NULL)) AND
        (cuenta_comun_inventario_snapshot = FALSE OR entidad_id_inventario_snapshot IS NOT NULL))) AND
      ((cuenta_comun_cogs_snapshot IS NULL AND entidad_type_cogs_snapshot IS NULL AND entidad_id_cogs_snapshot IS NULL) OR
       (cuenta_comun_cogs_snapshot IN (TRUE, FALSE) AND
        ((entidad_type_cogs_snapshot IS NULL AND entidad_id_cogs_snapshot IS NULL) OR
         (entidad_type_cogs_snapshot IS NOT NULL AND entidad_id_cogs_snapshot IS NOT NULL)) AND
        (cuenta_comun_cogs_snapshot = FALSE OR entidad_id_cogs_snapshot IS NOT NULL)))
    SQL
      name: 'asig_faltante_nc_dimensiones_coherentes'

    add_column :reversiones_asignaciones_regularizacion_faltantes, :cuenta_comun_inventario_snapshot, :boolean
    add_column :reversiones_asignaciones_regularizacion_faltantes, :entidad_type_inventario_snapshot, :string
    add_column :reversiones_asignaciones_regularizacion_faltantes, :entidad_id_inventario_snapshot, :bigint
    add_column :reversiones_asignaciones_regularizacion_faltantes, :cuenta_comun_cogs_snapshot, :boolean
    add_column :reversiones_asignaciones_regularizacion_faltantes, :entidad_type_cogs_snapshot, :string
    add_column :reversiones_asignaciones_regularizacion_faltantes, :entidad_id_cogs_snapshot, :bigint

    add_reference :movimientos_inventarios, :asignacion_faltante_nota_credito,
      foreign_key: { to_table: :asignaciones_faltantes_notas_credito, on_delete: :restrict }
    add_reference :movimientos_inventario_valorizados, :asignacion_faltante_nota_credito,
      foreign_key: { to_table: :asignaciones_faltantes_notas_credito, on_delete: :restrict }
    add_index :movimientos_inventarios, :asignacion_faltante_nota_credito_id, unique: true,
      where: 'asignacion_faltante_nota_credito_id IS NOT NULL', name: 'idx_mov_fisico_asig_faltante_nc_unico'
    add_index :movimientos_inventario_valorizados, :asignacion_faltante_nota_credito_id, unique: true,
      where: 'asignacion_faltante_nota_credito_id IS NOT NULL', name: 'idx_mov_wac_asig_faltante_nc_unico'
    add_check_constraint :movimientos_inventarios,
      "(COALESCE(evento, '') = 'asignacion_faltante_regularizada' AND asignacion_faltante_nota_credito_id IS NOT NULL) OR (COALESCE(evento, '') <> 'asignacion_faltante_regularizada' AND asignacion_faltante_nota_credito_id IS NULL)",
      name: 'mov_fisico_asig_faltante_nc_evento_coherente'
    add_check_constraint :movimientos_inventario_valorizados,
      "(tipo = 'asignacion_faltante_regularizada' AND asignacion_faltante_nota_credito_id IS NOT NULL) OR (tipo <> 'asignacion_faltante_regularizada' AND asignacion_faltante_nota_credito_id IS NULL)",
      name: 'mov_wac_asig_faltante_nc_tipo_coherente'

    remove_check_constraint :asignaciones_faltantes_notas_credito, name: 'asig_faltante_nc_snapshot_coherente'
    add_check_constraint :asignaciones_faltantes_notas_credito, <<~SQL.squish,
      cantidad_base > 0 AND valor_wac_snapshot >= 0 AND valor_funcional_cogs_snapshot >= 0 AND
      ((tipo = 'asignacion' AND reversa_de_id IS NULL) OR (tipo = 'reversa' AND reversa_de_id IS NOT NULL)) AND
      (((segmento = 'pendiente_no_entregado' AND estado = 'sellada') AND
        asignacion_regularizacion_faltante_id IS NULL AND movimiento_fisico_id IS NULL AND movimiento_wac_id IS NULL AND
        valor_wac_snapshot = 0 AND valor_funcional_cogs_snapshot = 0 AND cuenta_contable_inventario_id IS NULL AND
        cuenta_contable_costo_ventas_id IS NULL) OR
       ((segmento = 'cubierto_wac' AND estado = 'sellada') AND asignacion_regularizacion_faltante_id IS NULL AND
        movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND valor_wac_snapshot > 0) OR
       ((segmento = 'regularizado' AND estado = 'sellada') AND asignacion_regularizacion_faltante_id IS NOT NULL AND
        movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND valor_wac_snapshot > 0) OR
       ((segmento = 'regularizado' AND estado = 'pendiente' AND tipo = 'asignacion' AND reversa_de_id IS NULL) AND
        asignacion_regularizacion_faltante_id IS NOT NULL AND movimiento_fisico_id IS NULL AND movimiento_wac_id IS NULL AND
        valor_wac_snapshot > 0 AND costo_unitario_wac_snapshot > 0))
    SQL
      name: 'asig_faltante_nc_snapshot_coherente'
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM asignaciones_faltantes_notas_credito WHERE estado = 'pendiente')") == 't' ||
        select_value("SELECT EXISTS (SELECT 1 FROM movimientos_inventarios WHERE evento = 'asignacion_faltante_regularizada')") == 't' ||
        select_value("SELECT EXISTS (SELECT 1 FROM movimientos_inventario_valorizados WHERE tipo = 'asignacion_faltante_regularizada')") == 't'
      raise ActiveRecord::IrreversibleMigration, 'No se puede revertir mientras existan asignaciones pendientes o movimientos del writer regularizado.'
    end

    remove_check_constraint :asignaciones_faltantes_notas_credito, name: 'asig_faltante_nc_snapshot_coherente'
    add_check_constraint :asignaciones_faltantes_notas_credito, OLD_SNAPSHOT_CHECK,
      name: 'asig_faltante_nc_snapshot_coherente'
    remove_check_constraint :movimientos_inventarios, name: 'mov_fisico_asig_faltante_nc_evento_coherente'
    remove_check_constraint :movimientos_inventario_valorizados, name: 'mov_wac_asig_faltante_nc_tipo_coherente'
    remove_index :movimientos_inventarios, name: 'idx_mov_fisico_asig_faltante_nc_unico'
    remove_index :movimientos_inventario_valorizados, name: 'idx_mov_wac_asig_faltante_nc_unico'
    remove_reference :movimientos_inventarios, :asignacion_faltante_nota_credito,
      foreign_key: { to_table: :asignaciones_faltantes_notas_credito }
    remove_reference :movimientos_inventario_valorizados, :asignacion_faltante_nota_credito,
      foreign_key: { to_table: :asignaciones_faltantes_notas_credito }
    remove_check_constraint :asignaciones_faltantes_notas_credito, name: 'asig_faltante_nc_estado_valido'
    remove_column :asignaciones_faltantes_notas_credito, :estado
    remove_column :asignaciones_faltantes_notas_credito, :costo_unitario_wac_snapshot
    remove_check_constraint :asignaciones_faltantes_notas_credito, name: 'asig_faltante_nc_dimensiones_coherentes'
    remove_columns :asignaciones_faltantes_notas_credito, :cuenta_comun_inventario_snapshot,
      :entidad_type_inventario_snapshot, :entidad_id_inventario_snapshot, :cuenta_comun_cogs_snapshot,
      :entidad_type_cogs_snapshot, :entidad_id_cogs_snapshot
    remove_columns :reversiones_asignaciones_regularizacion_faltantes, :cuenta_comun_inventario_snapshot,
      :entidad_type_inventario_snapshot, :entidad_id_inventario_snapshot, :cuenta_comun_cogs_snapshot,
      :entidad_type_cogs_snapshot, :entidad_id_cogs_snapshot
  end
end
