require 'test_helper'

class NotaIdempotencyContractTest < ActiveSupport::TestCase
  test 'crear nota confirma la reserva idempotente antes de llamar al flujo DGII' do
    source = File.read(Rails.root.join('app/models/nota.rb'))
    create_method = source[source.index('def self.create_nota(params)')...source.index('def self.create_nota_transaction')]

    assert_includes create_method, "Inventario::Idempotency.key_from(params, wrapper: :nota)"
    assert_includes create_method, "entity_type: 'nota', action: 'create'"
    assert_includes create_method, 'Inventario::Idempotency.store_request!'
    assert_operator create_method.index('Inventario::Ledger.lock!'), :<, create_method.index('Inventario::Idempotency.store_request!')
    assert_operator create_method.index('Inventario::Idempotency.store_request!'), :<, create_method.index('create_nota_transaction')
    assert_includes create_method, "state: 'pending'"
    assert_includes create_method, 'return replay_nota_request(request) unless reservation_created'
    assert_includes create_method, "state: state"
  end

  test 'notas persisten detalles antes de aplicar balances y movimientos ligados a la fuente' do
    source = File.read(Rails.root.join('app/models/nota.rb'))
    transaction = source[source.index('def self.create_nota_transaction')...source.index('private_class_method def self.reasignar_secuencia_dgii')]

    assert_operator transaction.index('persist_nota_details!(nota)'), :<, transaction.index('apply_nota_balances_and_stock!')
    assert_includes transaction, 'detalle_origen: detalle'
    assert_includes transaction, 'origen: nota'
    assert_includes transaction, 'evento: \'nota_credito_devolucion\''
  end

  test 'el límite de devolución usa unidades base y conserva el acumulado de notas activas' do
    source = File.read(Rails.root.join('app/models/nota.rb'))
    applied = File.read(Rails.root.join('app/models/factura_aplicada.rb'))

    assert_includes source, 'BigDecimal(detail.cantidad_en_unidades.to_s)'
    assert_includes source, 'returned_by_source[detail_id] + pending_units > sold_units'
    assert_includes source, 'tipo_factura_id: [TiposNotasId.credito, TiposNotasId.credito_electronica].compact'
    assert_includes applied, 'tipo_factura_id: tipos_nota_credito'
    assert_includes applied, 'detalle.cantidad_en_unidades.to_d'
  end

  test 'el servidor deriva la unidad base y rechaza un valor enviado que no coincide' do
    source = File.read(Rails.root.join('app/models/detalle_factura_nota.rb'))

    assert_includes source, 'cantidad_base = (cantidad * factor).round(12, BigDecimal::ROUND_HALF_UP)'
    assert_includes source, 'enviada.round(12, BigDecimal::ROUND_HALF_UP) == cantidad_base'
    assert_includes source, 'cantidad comercial positiva debe representar al menos una unidad base'
    refute_match(/return cantidad_en_unidades if cantidad_en_unidades\.present\?/, source)
  end

  test 'la cantidad base de línea de nota se persiste como decimal y se serializa como número JSON' do
    migration = File.read(Rails.root.join('db/migrate/20261127150000_use_decimal_note_detail_base_quantities.rb'))
    serializer = File.read(Rails.root.join('app/serializers/detalle_factura_nota_serializer.rb'))

    assert_includes migration, 'precision: 30'
    assert_includes migration, 'scale: 12'
    assert_includes migration, 'ROUND(cantidad_en_unidades::numeric, 12)'
    assert_includes serializer, 'record.cantidad_en_unidades&.to_f'
  end

  test 'las notas de débito no restituyen existencia y la anulación revierte solo crédito' do
    source = File.read(Rails.root.join('app/models/nota.rb'))
    assert_includes source, 'next unless credit_note'
    cancellation = source[source.index('def self.anular_nota(params)')...source.index('def self.validate_nota_cancellation_scope!')]
    assert_includes cancellation, 'credit_note ? lock_note_source_movements!'
    assert_includes cancellation, 'reversa_de: movimiento_origen'
  end
end
