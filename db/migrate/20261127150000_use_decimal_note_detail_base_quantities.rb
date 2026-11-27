class UseDecimalNoteDetailBaseQuantities < ActiveRecord::Migration[7.2]
  def up
    change_column :detalles_facturas_notas, :cantidad_en_unidades, :decimal,
      precision: 30,
      scale: 12,
      using: 'ROUND(cantidad_en_unidades::numeric, 12)'
  end

  def down
    raise ActiveRecord::IrreversibleMigration,
      'Volver a float puede perder precisión en las devoluciones parciales registradas.'
  end
end
