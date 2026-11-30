class CreateClasificacionesFinancierasCuentas < ActiveRecord::Migration[7.2]
  def change
    create_table :clasificaciones_financieras_cuentas do |t|
      t.references :cuenta_contable, null: false,
        foreign_key: { to_table: :cuentas_contables, on_delete: :restrict }
      t.date :vigente_desde, null: false
      t.string :estado_resultados_categoria
      t.string :balance_categoria
      t.references :actor, foreign_key: { to_table: :users, on_delete: :restrict }
      t.string :motivo, null: false
      t.timestamps
    end

    add_index :clasificaciones_financieras_cuentas,
      [:cuenta_contable_id, :vigente_desde], unique: true,
      name: 'idx_clasificaciones_financieras_cuenta_vigencia'

    add_check_constraint :clasificaciones_financieras_cuentas, <<~SQL.squish,
      name: 'clasif_fin_cuenta_categoria_valida'
      (estado_resultados_categoria IS NULL OR estado_resultados_categoria IN (
        'heredar', 'ingreso', 'contraingreso', 'costo', 'contracosto', 'gasto',
        'gasto_financiero', 'otros_ingresos', 'otros_gastos'
      ))
      AND
      (balance_categoria IS NULL OR balance_categoria IN (
        'heredar', 'activo', 'contraactivo', 'pasivo', 'patrimonio'
      ))
      AND (estado_resultados_categoria IS NOT NULL OR balance_categoria IS NOT NULL)
    SQL

    add_check_constraint :clasificaciones_financieras_cuentas,
      "length(trim(motivo)) > 0 AND (actor_id IS NOT NULL OR (vigente_desde = DATE '0001-01-01' AND motivo = 'Clasificación declarativa del catálogo estándar.'))",
      name: 'clasif_fin_cuenta_actor_motivo_validos'
  end
end
