class AllowWacReversalForShortfallRows < ActiveRecord::Migration[7.2]
  def up
    remove_check_constraint :faltantes_inventario_valorizados,
      name: 'faltante_inventario_cantidades_validas'

    add_check_constraint :faltantes_inventario_valorizados, <<~SQL.squish,
      (tipo = 'faltante' AND reversa_de_id IS NULL AND cantidad_solicitada_base > 0 AND
        cantidad_cubierta_fisica_base >= 0 AND cantidad_faltante_base > 0 AND
        cantidad_cubierta_fisica_base < cantidad_solicitada_base AND
        ((cantidad_wac_cubierta_base IS NULL AND movimiento_wac_id IS NULL AND
          cantidad_faltante_base = cantidad_solicitada_base - cantidad_cubierta_fisica_base) OR
         (cantidad_wac_cubierta_base >= 0 AND cantidad_wac_cubierta_base = cantidad_cubierta_fisica_base AND
          cantidad_wac_cubierta_base < cantidad_solicitada_base AND
          cantidad_faltante_base = cantidad_solicitada_base - cantidad_wac_cubierta_base AND
          ((cantidad_wac_cubierta_base = 0 AND movimiento_wac_id IS NULL) OR
           (cantidad_wac_cubierta_base > 0 AND movimiento_wac_id IS NOT NULL))))) OR
      (tipo = 'reversa' AND reversa_de_id IS NOT NULL AND cantidad_solicitada_base = 0 AND
        cantidad_cubierta_fisica_base = 0 AND cantidad_faltante_base > 0 AND
        cantidad_wac_cubierta_base IS NULL)
    SQL
      name: 'faltante_inventario_cantidades_validas'
  end

  def down
    remove_check_constraint :faltantes_inventario_valorizados,
      name: 'faltante_inventario_cantidades_validas'

    add_check_constraint :faltantes_inventario_valorizados, <<~SQL.squish,
      (tipo = 'faltante' AND reversa_de_id IS NULL AND cantidad_solicitada_base > 0 AND
        cantidad_cubierta_fisica_base >= 0 AND cantidad_faltante_base > 0 AND
        cantidad_cubierta_fisica_base < cantidad_solicitada_base AND
        ((cantidad_wac_cubierta_base IS NULL AND movimiento_wac_id IS NULL AND
          cantidad_faltante_base = cantidad_solicitada_base - cantidad_cubierta_fisica_base) OR
         (cantidad_wac_cubierta_base >= 0 AND cantidad_wac_cubierta_base = cantidad_cubierta_fisica_base AND
          cantidad_wac_cubierta_base < cantidad_solicitada_base AND
          cantidad_faltante_base = cantidad_solicitada_base - cantidad_wac_cubierta_base AND
          ((cantidad_wac_cubierta_base = 0 AND movimiento_wac_id IS NULL) OR
           (cantidad_wac_cubierta_base > 0 AND movimiento_wac_id IS NOT NULL))))) OR
      (tipo = 'reversa' AND reversa_de_id IS NOT NULL AND cantidad_solicitada_base = 0 AND
        cantidad_cubierta_fisica_base = 0 AND cantidad_faltante_base > 0 AND
        cantidad_wac_cubierta_base IS NULL AND movimiento_wac_id IS NULL)
    SQL
      name: 'faltante_inventario_cantidades_validas'
  end
end
