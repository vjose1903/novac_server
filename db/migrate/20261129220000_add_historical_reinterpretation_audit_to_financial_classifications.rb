class AddHistoricalReinterpretationAuditToFinancialClassifications < ActiveRecord::Migration[7.2]
  def change
    add_column :clasificaciones_financieras_cuentas, :reinterpretacion_historica,
      :boolean, null: false, default: false
  end
end
