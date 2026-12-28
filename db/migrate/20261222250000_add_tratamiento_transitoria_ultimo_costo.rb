class AddTratamientoTransitoriaUltimoCosto < ActiveRecord::Migration[7.2]
  def change
    add_column :politicas_ultimo_costo, :tratamiento_transitoria, :string
  end
end
