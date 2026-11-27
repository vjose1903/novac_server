class AddCancellationAuditToNotas < ActiveRecord::Migration[7.2]
  def change
    add_column :notas, :anulada_at, :datetime
    add_reference :notas, :anulada_por, foreign_key: { to_table: :users }, index: true
    add_column :notas, :motivo_anulacion, :text
  end
end
