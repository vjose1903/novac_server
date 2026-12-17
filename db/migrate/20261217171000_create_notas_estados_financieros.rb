class CreateNotasEstadosFinancieros < ActiveRecord::Migration[7.2]
  def change
    create_table :notas_estados_financieros do |t|
      t.date :desde, null: false
      t.date :hasta, null: false
      t.date :anterior_desde, null: false
      t.date :anterior_hasta, null: false
      t.string :clave, null: false
      t.integer :version, null: false
      t.string :titulo, null: false
      t.text :contenido, null: false
      t.text :referencia, null: false
      t.references :cuenta_contable, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.string :huella, limit: 64, null: false
      t.jsonb :estados_snapshot, null: false
      t.timestamps
      t.index [:desde, :hasta, :anterior_desde, :anterior_hasta, :clave, :version], unique: true, name: 'idx_notas_estados_version'
    end
  end
end
