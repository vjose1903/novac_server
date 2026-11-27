class UseDecimalPhysicalInventoryQuantities < ActiveRecord::Migration[7.2]
  def up
    change_column :articulos, :existencia, :decimal,
      precision: 30,
      scale: 12,
      using: 'ROUND(existencia::numeric, 12)'

    change_column :movimientos_inventarios, :cantidad_en_unidades, :decimal,
      precision: 30,
      scale: 12,
      using: 'cantidad_en_unidades::numeric(30,12)'
  end

  def down
    raise ActiveRecord::IrreversibleMigration,
      'La migración incorpora precisión fraccionaria de inventario que no se puede convertir sin pérdida.'
  end
end
