class AddReconciliationAttemptsToDgiiSendJobs < ActiveRecord::Migration[7.2]
  def up
    execute <<~SQL
      ALTER TABLE dgii_send_jobs
      ADD COLUMN IF NOT EXISTS reconciliation_attempts integer NOT NULL DEFAULT 0
    SQL
    change_column_default :dgii_send_jobs, :reconciliation_attempts, 0
    change_column_null :dgii_send_jobs, :reconciliation_attempts, false, 0

    execute <<~SQL
      UPDATE dgii_send_jobs
      SET reconciliation_attempts = (
        SELECT COUNT(*)
        FROM dgii_send_job_attempts
        WHERE dgii_send_job_attempts.dgii_send_job_id = dgii_send_jobs.id
          AND dgii_send_job_attempts.stage = 'reconcile'
      )
    SQL
  end

  def down
    remove_column :dgii_send_jobs, :reconciliation_attempts if column_exists?(:dgii_send_jobs, :reconciliation_attempts)
  end
end
