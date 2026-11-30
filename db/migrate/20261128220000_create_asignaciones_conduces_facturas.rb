class CreateAsignacionesConducesFacturas < ActiveRecord::Migration[7.2]
  def change
    create_table :asignaciones_conduces_facturas do |t|
      t.references :detalle_factura, null: false, foreign_key: { on_delete: :restrict }
      t.references :detalle_conduce, null: false, foreign_key: { on_delete: :restrict }
      t.decimal :cantidad_base, precision: 30, scale: 12, null: false
      t.timestamps
    end

    add_index :asignaciones_conduces_facturas,
      [:detalle_factura_id, :detalle_conduce_id], unique: true,
      name: 'idx_asig_conduce_factura_par_unico'
    add_index :asignaciones_conduces_facturas, :detalle_conduce_id,
      name: 'idx_asig_conduce_factura_despacho'
    add_check_constraint :asignaciones_conduces_facturas, 'cantidad_base > 0',
      name: 'asig_conduce_factura_cantidad_positiva'
  end
end
