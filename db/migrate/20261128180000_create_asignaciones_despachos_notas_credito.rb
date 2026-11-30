class CreateAsignacionesDespachosNotasCredito < ActiveRecord::Migration[7.2]
  def change
    create_table :asignaciones_despachos_notas_credito do |t|
      t.references :detalle_factura_nota, null: false, foreign_key: true
      t.references :detalle_conduce, null: false, foreign_key: true
      t.decimal :cantidad_base, precision: 30, scale: 12, null: false
      t.timestamps
    end

    add_index :asignaciones_despachos_notas_credito,
      [:detalle_factura_nota_id, :detalle_conduce_id], unique: true,
      name: 'idx_asig_desp_nota_credito_unica'
    add_check_constraint :asignaciones_despachos_notas_credito, 'cantidad_base > 0',
      name: 'asig_desp_nota_credito_cantidad_positiva'
  end
end
