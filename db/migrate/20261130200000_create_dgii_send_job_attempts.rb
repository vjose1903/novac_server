class CreateDgiiSendJobAttempts < ActiveRecord::Migration[7.2]
  def change
    create_table :dgii_send_job_attempts do |t|
      t.references :dgii_send_job, null: false, foreign_key: true
      t.integer :attempt_number, null: false
      t.string :stage, null: false
      t.string :status, null: false, default: 'in_progress'
      t.string :fiscal_status
      t.string :track_id
      t.string :request_id
      t.string :error_code
      t.text :error_message
      t.datetime :started_at, null: false
      t.datetime :transmission_started_at
      t.datetime :finished_at
      t.timestamps
    end

    add_index :dgii_send_job_attempts, [:dgii_send_job_id, :attempt_number], unique: true, name: 'index_dgii_send_job_attempts_unique_number'
    add_index :dgii_send_job_attempts, :track_id
  end
end
