require 'test_helper'

class DetalleAsientoContableTest < ActiveSupport::TestCase
  Cuenta = Struct.new(:id, :is_control, :cuenta_control_id)
  Asiento = Struct.new(:id)
  DetalleAjeno = Struct.new(:cabeza_asiento_contable_id, :valor_debito, :valor_credito, :cuenta_contable_auxiliar_id)

  test 'rechaza un PATCH cuyo detalle pertenece a otro asiento sin modificarlo' do
    detalle_ajeno = DetalleAjeno.new(10, 75.0, nil, 20)
    padre_destino = Asiento.new(11)
    condiciones_consulta = nil
    relacion = Object.new
    relacion.define_singleton_method(:first) { nil }

    consulta = lambda do |condiciones|
      condiciones_consulta = condiciones
      relacion
    end

    CuentaContable.stub(:find_by, Cuenta.new(30, false, 3)) do
      DetalleAsientoContable.stub(:where, consulta) do
        respuesta = DetalleAsientoContable.create_update(
          { id: 55, cuenta_contable_auxiliar_id: 30, valor_debito: 80.0 },
          padre_destino,
          true
        )

        assert_not respuesta.status_valid
        assert_includes respuesta.get_msgs.first, 'no pertenece a este asiento'
      end
    end

    assert_equal({ id: 55, cabeza_asiento_contable_id: 11 }, condiciones_consulta)
    assert_equal [10, 75.0, nil, 20], detalle_ajeno.to_a
  end

  test 'escribe decimal autoritativo, dual-write float y conserva las claves JSON' do
    detalle = DetalleAsientoContable.new
    detalle.valor_debito = '0.100001'

    assert_equal BigDecimal('0.100001'), detalle.valor_debito
    assert_in_delta 0.100001, detalle[:valor_debito], 0.0000001

    serialized = DetalleAsientoContableSerializer.to_hash(detalle, all: true)
    assert_equal 0.100001, serialized[:valor_debito]
    assert_includes serialized.keys, :valor_debito
    assert_includes serialized.keys, :valor_credito
    assert_not_includes serialized.keys, :valor_debito_decimal

    json = JSON.parse(ActiveSupport::JSON.encode(serialized))
    assert_kind_of Numeric, json.fetch('valor_debito')
    assert_equal 0.100001, json.fetch('valor_debito')
  end

  test 'normaliza a seis decimales y rechaza importes que redondean a cero' do
    detalle = DetalleAsientoContable.new(valor_debito: '0.0000004')

    assert_equal BigDecimal('0.000000'), detalle.valor_debito

    detalle.otras_validaciones({})

    assert detalle.errors.full_messages.any? { |mensaje| mensaje.include?('mayor que cero') }
  end
end
