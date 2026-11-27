require 'test_helper'

class InventarioIdempotencyTest < ActiveSupport::TestCase
  test 'acepta clave tanto en raíz como en wrapper del documento' do
    assert_equal 'k-1', Inventario::Idempotency.key_from({ idempotency_key: 'k-1' })
    assert_equal 'k-2', Inventario::Idempotency.key_from({ historico_produccion: { idempotency_key: 'k-2' } }, wrapper: :historico_produccion)
  end

  test 'el fingerprint ignora orden de claves y excluye IDs de retry' do
    left = Inventario::Idempotency.payload_from({ id: nil, idempotency_key: 'a', b: 2, a: { y: 1, x: 3 } })
    right = Inventario::Idempotency.payload_from({ a: { x: 3, y: 1 }, b: 2, idempotency_key: 'b' })

    assert_equal Inventario::Idempotency.fingerprint(left), Inventario::Idempotency.fingerprint(right)
  end

  test 'rechaza una clave vacía o demasiado larga' do
    assert_raises Inventario::Idempotency::Error do
      Inventario::Idempotency.key_from({ idempotency_key: ' ' })
    end
    assert_raises Inventario::Idempotency::Error do
      Inventario::Idempotency.key_from({ idempotency_key: 'x' * 129 })
    end
  end

  test 'un mismo key con fingerprint distinto es conflicto' do
    record = Struct.new(:request_fingerprint).new('fingerprint-1')

    assert_same record, Inventario::Idempotency.resolve!(record, 'fingerprint-1')
    assert_raises Inventario::Idempotency::Conflict do
      Inventario::Idempotency.resolve!(record, 'fingerprint-2')
    end
  end
end
