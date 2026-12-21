class CreateCajaOperativa < ActiveRecord::Migration[7.0]
  def change
    create_table :caja_operativas do |t|
      t.date :fecha_operativa, null: false
      t.string :estado, null: false
      t.datetime :cerrada_at
      t.date :siguiente_fecha_laboral
      t.references :cerrada_por, foreign_key: { to_table: :users }
      t.references :cuadre_caja, foreign_key: { on_delete: :nullify }
      t.timestamps
    end
    add_index :caja_operativas, :fecha_operativa, unique: true

    create_table :caja_operativa_eventos do |t|
      t.references :caja_operativa, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.string :accion, null: false
      t.text :motivo
      t.timestamps
    end
  end
end
