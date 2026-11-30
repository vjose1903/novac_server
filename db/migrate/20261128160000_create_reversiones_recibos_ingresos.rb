class CreateReversionesRecibosIngresos < ActiveRecord::Migration[7.2]
  def change
    create_table :reversiones_recibos_ingresos do |t|
      t.references :recibos_ingreso, null: false, foreign_key: true,
        index: { unique: true, name: 'idx_reversiones_recibos_recibo' }
      t.references :contabilizacion_automatica_original, null: false,
        foreign_key: { to_table: :contabilizaciones_automaticas },
        index: { unique: true, name: 'idx_reversiones_recibos_evento' }
      t.references :cabeza_asiento_original, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables },
        index: { name: 'idx_reversiones_recibos_asiento_original' }
      t.references :cabeza_asiento_reverso, null: false,
        foreign_key: { to_table: :cabezas_asientos_contables },
        index: { unique: true, name: 'idx_reversiones_recibos_asiento_reverso' }
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end

    add_index :reversiones_recibos_ingresos, :request_key, unique: true,
      name: 'idx_reversiones_recibos_request_key'
  end
end
