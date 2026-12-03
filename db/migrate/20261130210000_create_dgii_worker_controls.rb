class CreateDgiiWorkerControls < ActiveRecord::Migration[7.2]
  def up
    create_table :dgii_worker_controls, id: false do |t|
      t.bigint :id, null: false, primary_key: true
      t.boolean :paused, null: false, default: false
      t.string :pause_reason
      t.datetime :heartbeat_at
      t.integer :circuit_failures, null: false, default: 0
      t.datetime :circuit_failure_since
      t.datetime :circuit_open_until
      t.timestamps
    end
    execute "INSERT INTO dgii_worker_controls (id, paused, circuit_failures, created_at, updated_at) VALUES (1, false, 0, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)"
  end

  def down
    drop_table :dgii_worker_controls
  end
end
