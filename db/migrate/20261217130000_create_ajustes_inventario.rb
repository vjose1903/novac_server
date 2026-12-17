class CreateAjustesInventario < ActiveRecord::Migration[7.2]
  def change
    create_table :ajustes_inventario do |t|
      t.references :articulo, null: false, foreign_key: true
      t.string :clase_ajuste, null: false
      t.date :fecha_efectiva, null: false
      t.decimal :cantidad_indicada, precision: 30, scale: 12, null: false
      t.decimal :cantidad_snapshot, precision: 30, scale: 12, null: false
      t.decimal :valor_snapshot, precision: 24, scale: 8, null: false
      t.references :ultimo_movimiento_wac, foreign_key: { to_table: :movimientos_inventario_valorizados }
      t.decimal :costo_entrada, precision: 24, scale: 10
      t.string :estado, null: false, default: 'borrador'
      t.text :motivo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.string :approval_request_key
      t.datetime :aprobada_at
      t.references :user_creador, null: false, foreign_key: { to_table: :users }
      t.references :user_aprobador, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :ajustes_inventario, :request_key, unique: true
    add_index :ajustes_inventario, :approval_request_key, unique: true
    add_check_constraint :ajustes_inventario, "clase_ajuste IN ('conteo', 'merma')", name: 'chk_ajustes_inventario_clase'
    add_check_constraint :ajustes_inventario, "estado IN ('borrador', 'aprobada')", name: 'chk_ajustes_inventario_estado'
    add_check_constraint :ajustes_inventario, 'cantidad_indicada >= 0 AND cantidad_snapshot >= 0 AND valor_snapshot >= 0', name: 'chk_ajustes_inventario_saldos'

    create_table :reversiones_ajustes_inventario do |t|
      t.references :ajuste_inventario, null: false, foreign_key: { to_table: :ajustes_inventario }, index: { unique: true }
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false
      t.string :request_fingerprint, null: false
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end
    add_index :reversiones_ajustes_inventario, :request_key, unique: true, name: 'idx_reversion_ajuste_inv_request'
  end
end
