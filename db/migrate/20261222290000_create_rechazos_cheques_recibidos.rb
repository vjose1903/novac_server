class CreateRechazosChequesRecibidos < ActiveRecord::Migration[7.2]
  def up
    add_column :configuraciones_cheques_recibidos, :tratamiento_rechazo, :string
    add_check_constraint :configuraciones_cheques_recibidos, "tratamiento_rechazo IS NULL OR tratamiento_rechazo = 'revertir_cobro'", name: 'chk_cheque_tratamiento_rechazo'
    create_table :rechazos_cheques_recibidos do |t|
      t.references :cheque_recibido, null: false, foreign_key: { to_table: :cheques_recibidos }, index: { unique: true }
      t.references :configuracion_cheques_recibidos, null: false, foreign_key: { to_table: :configuraciones_cheques_recibidos }, index: { name: 'idx_rechazo_cheque_config' }
      t.references :reversion_recibo_ingreso, null: false, foreign_key: { to_table: :reversiones_recibos_ingresos }, index: { unique: true }
      t.references :reversion_liquidacion_deposito, foreign_key: { to_table: :reversiones_liquidaciones_depositos }, index: { unique: true, name: 'idx_rechazo_cheque_reversion_deposito' }
      t.references :user, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.string :motivo, null: false, limit: 500
      t.string :evidencia_bancaria, null: false, limit: 500
      t.string :tratamiento_snapshot, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.timestamps
    end
    add_index :rechazos_cheques_recibidos, :request_key, unique: true
    add_check_constraint :rechazos_cheques_recibidos, "tratamiento_snapshot = 'revertir_cobro'", name: 'chk_rechazo_cheque_tratamiento'
    execute <<~SQL
      CREATE TRIGGER rechazo_cheque_inmutable BEFORE UPDATE OR DELETE ON rechazos_cheques_recibidos
        FOR EACH ROW EXECUTE FUNCTION proteger_cheque_recibido_historico();
    SQL
  end

  def down
    drop_table :rechazos_cheques_recibidos
    remove_check_constraint :configuraciones_cheques_recibidos, name: 'chk_cheque_tratamiento_rechazo'
    remove_column :configuraciones_cheques_recibidos, :tratamiento_rechazo
  end
end
