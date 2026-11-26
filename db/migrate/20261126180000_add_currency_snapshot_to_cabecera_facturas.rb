class AddCurrencySnapshotToCabeceraFacturas < ActiveRecord::Migration[7.0]
  def change
    add_reference :cabecera_facturas, :divisa, foreign_key: true
    add_reference :cabecera_facturas, :tasa_cambio, foreign_key: { to_table: :tasas_de_cambio }
    add_column :cabecera_facturas, :tasa_aplicada, :decimal, precision: 20, scale: 10
    add_column :cabecera_facturas, :tasa_fecha_aplicada, :date
    add_column :cabecera_facturas, :divisa_codigo_snapshot, :string
  end
end
