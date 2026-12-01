class DgiiSendJobAttempt < ApplicationRecord
  belongs_to :dgii_send_job

  validates :status, inclusion: { in: %w[in_progress queued sending sent_pending_validation accepted accepted_conditional rejected unknown needs_review] }
  validates :attempt_number, numericality: { only_integer: true, greater_than: 0 }
end
