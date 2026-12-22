class CreateImportacionesAperturaContable < ActiveRecord::Migration[7.2]
  def change
    create_table :aperturas_importaciones_contables do |t|
      t.references :apertura_contable, null: false, foreign_key: { to_table: :aperturas_contables }, index: { unique: true }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :lote, null: false
      t.string :huella, null: false
      t.date :fecha_asiento, null: false
      t.binary :archivo, null: false
      t.timestamps
    end
    add_index :aperturas_importaciones_contables, :lote, unique: true
  end
end
