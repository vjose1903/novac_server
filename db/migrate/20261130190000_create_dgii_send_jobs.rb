class CreateDgiiSendJobs < ActiveRecord::Migration[7.2]
  def up
    add_column :cabecera_facturas, :dgii_send_status, :string
    add_column :cabecera_facturas, :dgii_fiscal_status, :string
    add_column :cabecera_facturas, :dgii_sequence_status, :string
    add_column :cabecera_facturas, :dgii_contingency, :boolean, null: false, default: false
    add_column :notas, :dgii_send_status, :string
    add_column :notas, :dgii_fiscal_status, :string
    add_column :notas, :dgii_sequence_status, :string
    add_column :notas, :dgii_contingency, :boolean, null: false, default: false

    backfill_statuses('cabecera_facturas', "AND lower(coalesce(tipo, '')) <> 'compra' AND COALESCE(is_external, false) = false")
    backfill_statuses('notas')

    create_table :dgii_send_jobs do |t|
      t.string :document_type, null: false
      t.bigint :document_id, null: false
      t.string :encf
      t.jsonb :payload, null: false, default: {}
      t.jsonb :prepared_payload, null: false, default: {}
      t.string :status, null: false, default: 'queued'
      t.string :stage, null: false, default: 'preparing'
      t.string :fiscal_status
      t.string :sequence_status, null: false, default: 'reserved'
      t.string :customer_delivery_status, null: false, default: 'pending'
      t.datetime :customer_delivery_started_at
      t.datetime :customer_delivery_completed_at
      t.text :signed_xml_ciphertext
      t.text :signed_extended_xml_ciphertext
      t.string :signed_xml_sha256
      t.string :track_id
      t.jsonb :track_ids, null: false, default: []
      t.integer :attempts, null: false, default: 0
      t.datetime :next_attempt_at
      t.datetime :lease_expires_at
      t.string :lease_token
      t.string :last_error_code
      t.text :last_error_message
      t.datetime :last_attempt_at
      t.datetime :resolved_at
      t.timestamps
    end

    add_index :dgii_send_jobs, [:document_type, :document_id], unique: true
    add_index :dgii_send_jobs, [:status, :next_attempt_at, :created_at], name: 'index_dgii_send_jobs_for_worker'
    add_index :dgii_send_jobs, :lease_expires_at
    add_index :dgii_send_jobs, :track_id
    add_index :dgii_send_jobs, :encf, unique: true, where: 'encf IS NOT NULL', name: 'index_dgii_send_jobs_unique_encf'
    add_check_constraint :dgii_send_jobs,
      "status IN ('queued', 'sending', 'sent_pending_validation', 'accepted', 'accepted_conditional', 'rejected', 'unknown', 'needs_review')",
      name: 'dgii_send_jobs_status_check'
    add_check_constraint :dgii_send_jobs,
      "sequence_status IN ('reserved', 'unused', 'used', 'unknown')",
      name: 'dgii_send_jobs_sequence_status_check'
  end

  def down
    drop_table :dgii_send_jobs
    remove_column :notas, :dgii_contingency
    remove_column :notas, :dgii_sequence_status
    remove_column :notas, :dgii_fiscal_status
    remove_column :notas, :dgii_send_status
    remove_column :cabecera_facturas, :dgii_contingency
    remove_column :cabecera_facturas, :dgii_sequence_status
    remove_column :cabecera_facturas, :dgii_fiscal_status
    remove_column :cabecera_facturas, :dgii_send_status
  end

  private

  def backfill_statuses(table, additional_condition = '')
    execute <<~SQL
      UPDATE #{table}
      SET dgii_fiscal_status = CASE lower(coalesce(is_aceptada, ''))
            WHEN 'aceptado' THEN 'accepted'
            WHEN 'aceptado condicional' THEN 'accepted_conditional'
            WHEN 'rechazado' THEN 'rejected'
            ELSE NULL
          END,
          dgii_send_status = CASE lower(coalesce(is_aceptada, ''))
            WHEN 'aceptado' THEN 'accepted'
            WHEN 'aceptado condicional' THEN 'accepted_conditional'
            WHEN 'rechazado' THEN 'rejected'
            WHEN 'en proceso' THEN 'sent_pending_validation'
            ELSE 'needs_review'
          END,
          dgii_sequence_status = CASE
            WHEN "trackId" IS NOT NULL OR lower(coalesce(is_aceptada, '')) IN ('aceptado', 'aceptado condicional', 'rechazado', 'en proceso') THEN 'used'
            ELSE 'unknown'
          END
      WHERE serie = 'electronica' #{additional_condition}
    SQL
  end
end
