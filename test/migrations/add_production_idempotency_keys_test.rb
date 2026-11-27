require 'test_helper'

class AddProductionIdempotencyKeysTest < ActiveSupport::TestCase
  test 'guarda la clave y fingerprint con unicidad por tipo de registro' do
    migration = File.read(Rails.root.join('db/migrate/20261127100000_add_production_idempotency_keys.rb'))
    schema = File.read(Rails.root.join('db/schema.rb'))

    assert_includes migration, '%i[producciones historico_producciones]'
    assert_includes migration, "where: 'idempotency_key IS NOT NULL'"
    assert_includes schema, 'idx_producciones_idempotency_key'
    assert_includes schema, 'idx_historico_producciones_idempotency_key'
    assert_includes schema, 'request_fingerprint", limit: 64'
  end
end
