class AddDriveArchiveTrackingToDgiiSendJobs < ActiveRecord::Migration[7.2]
  def up
    add_column :dgii_send_jobs, :drive_archive_status, :string, null: false, default: 'not_required'
    add_column :dgii_send_jobs, :drive_archive_attempts, :integer, null: false, default: 0
    add_column :dgii_send_jobs, :drive_archive_next_attempt_at, :datetime
    add_column :dgii_send_jobs, :drive_archive_started_at, :datetime
    add_column :dgii_send_jobs, :drive_archive_completed_at, :datetime
    add_column :dgii_send_jobs, :drive_archive_last_error, :text

    add_index :dgii_send_jobs, [:drive_archive_status, :drive_archive_next_attempt_at, :id],
      name: 'index_dgii_send_jobs_for_drive_archive'

    execute <<~SQL
      UPDATE dgii_send_jobs
      SET drive_archive_status = 'pending', drive_archive_next_attempt_at = NULL
      WHERE signed_xml_ciphertext IS NOT NULL
        AND (sequence_status = 'used' OR track_id IS NOT NULL)
        AND status IN ('sent_pending_validation', 'accepted', 'accepted_conditional', 'rejected', 'needs_review')
    SQL
  end

  def down
    remove_index :dgii_send_jobs, name: 'index_dgii_send_jobs_for_drive_archive'
    remove_column :dgii_send_jobs, :drive_archive_last_error
    remove_column :dgii_send_jobs, :drive_archive_completed_at
    remove_column :dgii_send_jobs, :drive_archive_started_at
    remove_column :dgii_send_jobs, :drive_archive_next_attempt_at
    remove_column :dgii_send_jobs, :drive_archive_attempts
    remove_column :dgii_send_jobs, :drive_archive_status
  end
end
