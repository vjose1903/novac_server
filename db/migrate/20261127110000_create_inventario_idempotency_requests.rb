class CreateInventarioIdempotencyRequests < ActiveRecord::Migration[7.2]
  def change
    create_table :inventario_idempotency_requests do |t|
      t.string :entity_type, null: false, limit: 40
      t.string :action, null: false, limit: 20
      t.string :idempotency_key, null: false, limit: 128
      t.string :request_fingerprint, null: false, limit: 64
      t.bigint :record_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.jsonb :response_payload, null: false, default: {}
      t.timestamps
    end

    add_index :inventario_idempotency_requests,
      %i[entity_type action idempotency_key],
      unique: true,
      name: 'idx_inventario_idempotency_scope_key'
    add_index :inventario_idempotency_requests,
      %i[entity_type record_id],
      name: 'idx_inventario_idempotency_entity_record'
  end
end
