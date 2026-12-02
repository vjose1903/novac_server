class AddTransmissionStartedAtToDgiiSendJobAttempts < ActiveRecord::Migration[7.2]
  def change
    unless column_exists?(:dgii_send_job_attempts, :transmission_started_at)
      add_column :dgii_send_job_attempts, :transmission_started_at, :datetime
    end
  end
end
