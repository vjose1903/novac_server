class CreateReversionesAjustesExistenciaIniciales < ActiveRecord::Migration[7.2]
  def change
    create_table :reversiones_ajustes_existencia_iniciales do |t|
      t.references :ajuste_existencia_inicial, null: false,
        foreign_key: { to_table: :ajustes_existencia_iniciales }, index: { unique: true }
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end

    add_index :reversiones_ajustes_existencia_iniciales, :request_key, unique: true,
      name: 'idx_reversiones_ajuste_inicial_request_key'
  end
end
