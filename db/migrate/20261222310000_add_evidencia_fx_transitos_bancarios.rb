class AddEvidenciaFxTransitosBancarios < ActiveRecord::Migration[7.2]
  def change
    add_column :transitos_bancarios, :divisa_id_snapshot, :bigint
    add_column :transitos_bancarios, :divisa_codigo_snapshot, :string
    add_column :transitos_bancarios, :monto_divisa_snapshot, :decimal, precision: 20, scale: 6
    add_column :transitos_bancarios, :tasa_snapshot, :decimal, precision: 20, scale: 10
    add_column :transitos_bancarios, :fecha_tasa_snapshot, :date
    add_check_constraint :transitos_bancarios, <<~SQL.squish, name: 'chk_transito_fx_completo'
      (divisa_id_snapshot IS NULL AND divisa_codigo_snapshot IS NULL AND monto_divisa_snapshot IS NULL AND tasa_snapshot IS NULL AND fecha_tasa_snapshot IS NULL)
      OR (divisa_id_snapshot IS NOT NULL AND divisa_codigo_snapshot IS NOT NULL AND monto_divisa_snapshot IS NOT NULL AND monto_divisa_snapshot <> 0 AND tasa_snapshot > 0 AND fecha_tasa_snapshot IS NOT NULL)
    SQL
  end
end
