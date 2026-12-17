class CreateReversionesPagosContables < ActiveRecord::Migration[7.2]
  def change
    create_table :reversiones_pagos_contables do |t|
      t.references :pago_factura, null: false, foreign_key: true, index: { unique: true, name: 'idx_rev_pago_contable' }
      t.references :contabilizacion_original, null: false, foreign_key: { to_table: :contabilizaciones_automaticas }, index: { name: 'idx_rev_pago_contable_evento' }
      t.references :cabeza_asiento_reverso, null: false, foreign_key: { to_table: :cabezas_asientos_contables }, index: { unique: true, name: 'idx_rev_pago_contable_asiento' }
      t.references :user, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false, index: { unique: true }
      t.string :request_fingerprint, null: false
      t.timestamps
    end
  end
end
