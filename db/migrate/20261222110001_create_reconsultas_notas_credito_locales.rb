class CreateReconsultasNotasCreditoLocales < ActiveRecord::Migration[7.2]
  def change
    create_table :reconsultas_notas_credito_locales do |t|
      t.references :reserva_nota_credito_electronica_local, null: false, index: { name: 'idx_reconsulta_nota_elec_reserva' },
        foreign_key: { to_table: :reservas_notas_credito_electronicas_locales, name: 'fk_reconsulta_nota_elec_reserva' }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :clave, limit: 128, null: false
      t.string :motivo, limit: 1000, null: false
      t.string :estado_fiscal_previo, null: false
      t.string :encf, null: false
      t.timestamps
    end
    add_index :reconsultas_notas_credito_locales, :clave, unique: true, name: 'idx_reconsulta_nota_elec_clave'
  end
end
