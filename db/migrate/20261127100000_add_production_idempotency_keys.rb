class AddProductionIdempotencyKeys < ActiveRecord::Migration[7.2]
  def change
    %i[producciones historico_producciones].each do |table|
      add_column table, :idempotency_key, :string, limit: 128
      add_column table, :request_fingerprint, :string, limit: 64
      add_index table, :idempotency_key, unique: true,
        where: 'idempotency_key IS NOT NULL',
        name: "idx_#{table}_idempotency_key"
    end
  end
end
