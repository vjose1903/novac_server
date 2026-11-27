require 'test_helper'

class MovimientosInventariosIdempotencyContractTest < ActiveSupport::TestCase
  test 'manual adjustment requires a stable idempotency key and fingerprints the actor and payload' do
    source = File.read(Rails.root.join('app/controllers/movimientos_inventarios_controller.rb'))

    assert_includes source, 'Inventario::Idempotency.key_from(params, wrapper: :movimientos_inventarios)'
    assert_includes source, 'Inventario::Idempotency.payload_from(params, wrapper: :movimientos_inventarios)'
    assert_includes source, "'actor_id' => get_current_user['id']"
    assert_includes source, 'request_fingerprint: fingerprint'
  end

  test 'manual adjustment stores a self-origin after the physical movement has an id' do
    source = File.read(Rails.root.join('app/services/inventario/movimiento_fisico.rb'))

    assert_includes source, "if accion == 'movimiento' && padre.nil? && origen.nil?"
    assert_includes source, "registro.origen_type = 'MovimientosInventario'"
    assert_includes source, 'registro.origen_id = registro.id'
  end
end
