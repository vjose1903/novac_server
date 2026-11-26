class CreateTransicionesMensualesPeriodoFiscal < ActiveRecord::Migration[7.2]
  def up
    execute 'LOCK TABLE detalles_periodos_fiscales IN ACCESS EXCLUSIVE MODE'
    duplicate = select_value(<<~SQL)
      SELECT periodo_fiscal_id
      FROM detalles_periodos_fiscales
      GROUP BY periodo_fiscal_id
      HAVING COUNT(*) > 1
      LIMIT 1
    SQL
    if duplicate
      raise ActiveRecord::MigrationError,
        "No se puede imponer un detalle mensual único: el período fiscal #{duplicate} tiene más de un detalle."
    end

    remove_index :detalles_periodos_fiscales, name: 'index_detalles_periodos_fiscales_on_periodo_fiscal_id'
    add_index :detalles_periodos_fiscales, :periodo_fiscal_id,
      unique: true, name: 'index_detalles_periodos_fiscales_on_periodo_fiscal_id'

    create_table :transiciones_mensuales_periodos_fiscales do |t|
      t.references :periodo_fiscal, null: false, foreign_key: true
      t.references :detalle_periodo_fiscal, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :accion, null: false
      t.boolean :estado_anterior
      t.boolean :estado_nuevo, null: false
      t.text :motivo
      t.datetime :fecha, null: false
      t.timestamps
    end

    add_index :transiciones_mensuales_periodos_fiscales,
      %i[periodo_fiscal_id fecha], name: 'idx_transiciones_mensuales_periodo_fecha'
  end

  def down
    drop_table :transiciones_mensuales_periodos_fiscales
    remove_index :detalles_periodos_fiscales, name: 'index_detalles_periodos_fiscales_on_periodo_fiscal_id'
    add_index :detalles_periodos_fiscales, :periodo_fiscal_id,
      name: 'index_detalles_periodos_fiscales_on_periodo_fiscal_id'
  end
end
