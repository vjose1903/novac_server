class CreateContabilizacionesAutomaticas < ActiveRecord::Migration[7.2]
  def change
    create_table :contabilizaciones_automaticas do |t|
      t.string :idempotency_key, null: false
      t.string :evento_key, null: false
      t.string :origen_type, null: false
      t.bigint :origen_id, null: false
      t.integer :revision, null: false
      t.string :fingerprint, null: false
      t.string :plantilla_key, null: false
      t.integer :plantilla_version, null: false
      t.date :fecha, null: false
      t.string :estado, null: false, default: 'pendiente'
      t.integer :intentos, null: false, default: 0
      t.text :ultimo_error
      t.datetime :ultimo_intento_at
      t.datetime :procesado_at
      t.references :cabeza_asiento_contable,
        foreign_key: { to_table: :cabezas_asientos_contables }, index: false
      t.timestamps
    end

    add_index :contabilizaciones_automaticas, :idempotency_key, unique: true,
      name: 'idx_contabilizaciones_automaticas_idempotencia'
    add_index :contabilizaciones_automaticas,
      [:evento_key, :origen_type, :origen_id, :revision], unique: true,
      name: 'idx_contabilizaciones_automaticas_evento_origen_revision'
    add_index :contabilizaciones_automaticas, :estado,
      name: 'idx_contabilizaciones_automaticas_estado'
    add_index :contabilizaciones_automaticas, :cabeza_asiento_contable_id, unique: true,
      name: 'idx_contabilizaciones_automaticas_asiento'
  end
end
