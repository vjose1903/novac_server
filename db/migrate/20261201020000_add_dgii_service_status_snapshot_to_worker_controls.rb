class AddDgiiServiceStatusSnapshotToWorkerControls < ActiveRecord::Migration[7.2]
  def change
    add_column :dgii_worker_controls, :dgii_service_status_snapshot, :jsonb
  end
end
