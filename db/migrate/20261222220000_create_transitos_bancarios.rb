class CreateTransitosBancarios < ActiveRecord::Migration[7.2]
  def change
    create_table :transitos_bancarios do |t|
      t.references :conciliacion_bancaria, null: false, foreign_key: { to_table: :conciliaciones_bancarias }, index: false
      t.references :detalle_asiento_contable, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: false
      t.references :usuario, null: false, foreign_key: { to_table: :users }
      t.string :tipo, null: false
      t.string :motivo, null: false
      t.string :request_key, null: false
      t.decimal :monto_snapshot, precision: 20, scale: 6, null: false
      t.date :fecha_snapshot, null: false
      t.string :codigo_snapshot, null: false
      t.timestamps
    end
    add_index :transitos_bancarios, [:conciliacion_bancaria_id, :detalle_asiento_contable_id], unique: true, name: 'idx_transito_con_detalle'
    add_index :transitos_bancarios, [:conciliacion_bancaria_id, :request_key], unique: true, name: 'idx_transito_con_clave'
  end
end
