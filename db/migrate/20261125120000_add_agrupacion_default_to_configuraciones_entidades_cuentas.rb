class AddAgrupacionDefaultToConfiguracionesEntidadesCuentas < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_entidades_cuentas, :agrupacion_default, :string
  end
end
