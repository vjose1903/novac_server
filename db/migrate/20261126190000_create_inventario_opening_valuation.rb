class CreateInventarioOpeningValuation < ActiveRecord::Migration[7.2]
  def change
    create_table :apertura_inventarios do |t|
      t.string :estado, null: false, default: 'borrador'
      t.date :fecha_corte, null: false
      t.string :request_key, null: false
      t.string :approval_request_key
      t.references :user_creador, null: false, foreign_key: { to_table: :users }
      t.references :user_actualizador, foreign_key: { to_table: :users }
      t.references :user_aprobador, foreign_key: { to_table: :users }
      t.datetime :aprobada_at
      t.timestamps
    end

    add_index :apertura_inventarios, :request_key, unique: true,
      name: 'idx_aperturas_inventario_request_key'
    add_index :apertura_inventarios, :approval_request_key, unique: true,
      name: 'idx_aperturas_inventario_approval_key'
    add_index :apertura_inventarios, :estado, unique: true, where: "estado = 'aprobada'",
      name: 'idx_aperturas_inventario_una_aprobada'

    create_table :apertura_inventario_detalles do |t|
      t.references :apertura_inventario, null: false, foreign_key: true
      t.references :articulo, null: false, foreign_key: true
      t.decimal :cantidad_base, precision: 20, scale: 6, null: false
      t.decimal :costo_unitario_funcional, precision: 24, scale: 10, null: false
      t.decimal :valor_funcional, precision: 24, scale: 8, null: false
      t.decimal :existencia_snapshot, precision: 30, scale: 12, null: false
      t.datetime :articulo_updated_at_snapshot, null: false
      t.timestamps
    end

    add_index :apertura_inventario_detalles,
      %i[apertura_inventario_id articulo_id], unique: true,
      name: 'idx_apertura_inventario_detalles_unique'

    create_table :saldos_inventario_valorizados do |t|
      t.references :articulo, null: false, foreign_key: true
      t.decimal :cantidad_base, precision: 20, scale: 6, null: false, default: 0
      t.decimal :valor_funcional, precision: 24, scale: 8, null: false, default: 0
      t.decimal :costo_promedio_funcional, precision: 26, scale: 12, null: false, default: 0
      t.timestamps
    end

    add_index :saldos_inventario_valorizados, :articulo_id, unique: true,
      name: 'idx_saldos_inventario_valorizados_articulo'

    create_table :movimientos_inventario_valorizados do |t|
      t.references :articulo, null: false, foreign_key: true
      t.references :apertura_inventario_detalle, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.string :tipo, null: false, default: 'apertura'
      t.decimal :cantidad_base, precision: 20, scale: 6, null: false
      t.decimal :costo_unitario_funcional, precision: 24, scale: 10, null: false
      t.decimal :valor_funcional, precision: 24, scale: 8, null: false
      t.references :user, null: false, foreign_key: true
      t.string :request_key, null: false
      t.timestamps
    end

    add_index :movimientos_inventario_valorizados, :apertura_inventario_detalle_id, unique: true,
      name: 'idx_movimientos_inventario_valorizados_detalle'
    add_index :movimientos_inventario_valorizados, :request_key, unique: true,
      name: 'idx_movimientos_inventario_valorizados_request_key'
    add_index :movimientos_inventario_valorizados, %i[articulo_id fecha_efectiva],
      name: 'idx_movimientos_inventario_valorizados_articulo_fecha'
  end
end
