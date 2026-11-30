class CreateReversionesCabecerasConduces < ActiveRecord::Migration[7.2]
  def change
    create_table :reversiones_cabeceras_conduces do |t|
      t.references :cabecera_conduce, null: false, foreign_key: true,
        index: { unique: true, name: 'idx_reversiones_conduces_cabecera' }
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end

    add_index :reversiones_cabeceras_conduces, :request_key, unique: true,
      name: 'idx_reversiones_conduces_request_key'
  end
end
