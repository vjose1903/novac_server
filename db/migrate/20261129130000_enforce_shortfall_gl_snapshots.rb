class EnforceShortfallGlSnapshots < ActiveRecord::Migration[7.2]
  def change
    add_check_constraint :asignaciones_regularizacion_faltantes,
      "contabilidad_habilitada_snapshot = TRUE AND valor_funcional_contable_snapshot = round(valor_wac_snapshot, 6)",
      name: 'asig_faltante_gl_valor_coincide_wac_redondeado'
  end
end
