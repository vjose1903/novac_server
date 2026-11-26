class AddPoliciesToConfiguracionesCierresAnuales < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_cierres_anuales, :fecha_reverso, :string
    add_column :configuraciones_cierres_anuales, :tratamiento_dimensiones, :string
    add_column :configuraciones_cierres_anuales, :nominal_inactiva, :string
  end
end
