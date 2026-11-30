class CreateReversionesProducciones < ActiveRecord::Migration[7.0]
  def change
    create_table :reversiones_producciones do |t|
      t.references :produccion, null: false, foreign_key: { on_delete: :restrict }, index: { unique: true }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.date :fecha_efectiva, null: false
      t.string :motivo, null: false, limit: 1000
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false

      t.timestamps
    end

    add_index :reversiones_producciones, :request_key, unique: true
  end
end
