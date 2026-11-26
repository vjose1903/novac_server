class AddStockEventSnapshotToAdvancedInvoices < ActiveRecord::Migration[7.2]
  RETIRADO_ACTIVO_BACKFILL_SQL = <<~SQL.freeze
    UPDATE detalle_facturas
    SET retirado = COALESCE((
      SELECT SUM(detalle_conduces.cantidad_en_unidades)
      FROM detalle_conduces
      INNER JOIN cabecera_conduces ON cabecera_conduces.id = detalle_conduces.cabecera_conduce_id
      WHERE detalle_conduces.detalle_factura_id = detalle_facturas.id
        AND cabecera_conduces.estado = TRUE
    ), 0)
    FROM cabecera_facturas
    WHERE detalle_facturas.cabecera_factura_id = cabecera_facturas.id
      AND cabecera_facturas.is_adelantada = TRUE
  SQL

  def up
    add_column :cabecera_facturas, :evento_salida_factura_adelantada, :string
    add_column :detalle_conduces, :evento_salida_factura_adelantada, :string

    # Las facturas históricas ya descontaron existencia al facturarse. Conservar
    # esa semántica evita volver a descontarlas cuando se cree un conduce.
    execute <<~SQL
      UPDATE cabecera_facturas
      SET evento_salida_factura_adelantada = 'al_facturar'
      WHERE is_adelantada = TRUE
    SQL

    # El flujo anterior aumentaba `retirado` al crear conduces, pero no lo
    # reducía al anularlos. Reconstruir el saldo desde los conduces aún activos.
    execute RETIRADO_ACTIVO_BACKFILL_SQL

    # Antes de introducir la política, todos los conduces ligados a una factura
    # adelantada también descontaban existencia. Conservar ese efecto histórico
    # para que una anulación futura reponga la cantidad que realmente salió.
    execute <<~SQL
      UPDATE detalle_conduces
      SET evento_salida_factura_adelantada = 'al_conducir'
      FROM detalle_facturas, cabecera_facturas
      WHERE detalle_conduces.detalle_factura_id = detalle_facturas.id
        AND detalle_facturas.cabecera_factura_id = cabecera_facturas.id
        AND cabecera_facturas.is_adelantada = TRUE
    SQL
  end

  def down
    remove_column :detalle_conduces, :evento_salida_factura_adelantada
    remove_column :cabecera_facturas, :evento_salida_factura_adelantada
  end
end
