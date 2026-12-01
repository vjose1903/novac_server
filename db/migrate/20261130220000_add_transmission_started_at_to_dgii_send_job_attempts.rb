class AddTransmissionStartedAtToDgiiSendJobAttempts < ActiveRecord::Migration[7.2]
  def change
    add_column :dgii_send_job_attempts, :transmission_started_at, :datetime
  end
end
