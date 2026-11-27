class UseDecimalConduceDispatchQuantities < ActiveRecord::Migration[7.2]
  def up
    change_column :detalle_facturas, :retirado, :decimal, precision: 30, scale: 12,
      using: 'retirado::numeric(30,12)'
    change_column :detalle_facturas, :cantidad_en_unidades, :decimal, precision: 30, scale: 12,
      using: 'cantidad_en_unidades::numeric(30,12)'
    change_column :detalle_conduces, :cantidad_en_unidades, :decimal, precision: 30, scale: 12,
      using: 'cantidad_en_unidades::numeric(30,12)'
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Volver a float puede perder precisión en despachos parciales ya registrados.'
  end
end
