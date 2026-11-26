class AddDecimalValuesToDetallesAsientosContables < ActiveRecord::Migration[7.2]
  def up
    validar_datos_legacy!

    add_column :detalles_asientos_contables, :valor_debito_decimal, :decimal, precision: 20, scale: 6
    add_column :detalles_asientos_contables, :valor_credito_decimal, :decimal, precision: 20, scale: 6

    # Reproduce una conversión uniforme: primero float8 a numeric y luego redondeo a seis decimales.
    execute <<~SQL
      UPDATE detalles_asientos_contables
      SET valor_debito_decimal = round(valor_debito::numeric, 6)
      WHERE valor_debito IS NOT NULL;
    SQL

    execute <<~SQL
      UPDATE detalles_asientos_contables
      SET valor_credito_decimal = round(valor_credito::numeric, 6)
      WHERE valor_credito IS NOT NULL;
    SQL
  end

  def down
    remove_column :detalles_asientos_contables, :valor_debito_decimal
    remove_column :detalles_asientos_contables, :valor_credito_decimal
  end

  private

  def validar_datos_legacy!
    %w[valor_debito valor_credito].each do |columna|
      especiales = select_value(<<~SQL).to_i
        SELECT COUNT(*)
        FROM detalles_asientos_contables
        WHERE #{columna}::text IN ('NaN', 'Infinity', '-Infinity')
      SQL
      raise "Backfill detenido: #{columna} contiene #{especiales} valores NaN/Infinity; corríjalos antes de migrar." if especiales.positive?

      fuera_de_rango = select_value(<<~SQL).to_i
        SELECT COUNT(*)
        FROM detalles_asientos_contables
        WHERE #{columna} IS NOT NULL
          AND (#{columna}::numeric > 99999999999999.999999 OR #{columna}::numeric < -99999999999999.999999)
      SQL
      if fuera_de_rango.positive?
        raise "Backfill detenido: #{columna} contiene #{fuera_de_rango} valores fuera del rango decimal(20,6)."
      end
    end
  end
end
