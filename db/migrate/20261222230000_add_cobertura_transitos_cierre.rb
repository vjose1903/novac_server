class AddCoberturaTransitosCierre < ActiveRecord::Migration[7.2]
  def change
    add_column :conciliaciones_bancarias, :cobertura_transitos_snapshot, :jsonb
  end
end
