class AddDgiiContingencyModeToWorkerControls < ActiveRecord::Migration[7.2]
  def change
    add_column :dgii_worker_controls, :dgii_contingency_mode, :boolean, default: false, null: false
    add_column :dgii_worker_controls, :dgii_queue_drained_at, :datetime
  end
end
