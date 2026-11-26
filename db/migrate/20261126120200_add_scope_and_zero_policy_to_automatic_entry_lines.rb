class AddScopeAndZeroPolicyToAutomaticEntryLines < ActiveRecord::Migration[7.2]
  def change
    add_column :lineas_plantillas_asientos_automaticos, :ambito, :string, null: false, default: 'documento'
    add_column :lineas_plantillas_asientos_automaticos, :omitir_si_cero, :boolean, null: false, default: false
  end
end
