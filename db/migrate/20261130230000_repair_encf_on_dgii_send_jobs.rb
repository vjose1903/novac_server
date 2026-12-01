class RepairEncfOnDgiiSendJobs < ActiveRecord::Migration[7.2]
  def up
    add_column :dgii_send_jobs, :encf, :string unless column_exists?(:dgii_send_jobs, :encf)
    unless index_exists?(:dgii_send_jobs, :encf, name: 'index_dgii_send_jobs_unique_encf')
      add_index :dgii_send_jobs, :encf, unique: true,
        where: 'encf IS NOT NULL', name: 'index_dgii_send_jobs_unique_encf'
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'No se elimina el e-NCF de trabajos DGII existentes.'
  end
end
