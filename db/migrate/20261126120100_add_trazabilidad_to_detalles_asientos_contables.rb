class AddTrazabilidadToDetallesAsientosContables < ActiveRecord::Migration[7.2]
  def change
    add_reference :detalles_asientos_contables, :tercero, polymorphic: true,
      index: { name: 'idx_detalles_asientos_tercero' }
    add_reference :detalles_asientos_contables, :origen, polymorphic: true,
      index: { name: 'idx_detalles_asientos_origen' }
    add_reference :detalles_asientos_contables, :origen_detalle, polymorphic: true,
      index: { name: 'idx_detalles_asientos_origen_detalle' }
    add_reference :detalles_asientos_contables, :entidad, polymorphic: true,
      index: { name: 'idx_detalles_asientos_entidad' }
    add_column :detalles_asientos_contables, :cuenta_comun, :boolean, null: false, default: false
  end
end
