require 'test_helper'

class CabezaAsientoContableTest < ActiveSupport::TestCase
  Line = Struct.new(:valor_debito, :valor_credito)

  test 'rechaza asientos sin líneas y los deja sin validar' do
    asiento = CabezaAsientoContable.new(is_validated: true)

    result = asiento.validate_detalles_amount([])

    assert_not result.status_valid
    assert_includes result.get_msgs.first, 'al menos una línea'
    assert_equal false, asiento.is_validated
  end

  test 'valida líneas con importes positivos y totales balanceados' do
    asiento = CabezaAsientoContable.new
    lines = [Line.new(BigDecimal('0.10'), nil), Line.new(nil, BigDecimal('0.03')), Line.new(nil, BigDecimal('0.07'))]

    result = asiento.validate_detalles_amount(lines)

    assert result.status_valid
    assert_equal true, asiento.is_validated
  end

  test 'valida el balance después de redondear cada línea a seis decimales' do
    asiento = CabezaAsientoContable.new
    debito = DetalleAsientoContable.new(valor_debito: '0.0000014')
    credito = DetalleAsientoContable.new(valor_credito: '0.0000016')

    result = asiento.validate_detalles_amount([debito, credito])

    assert_not result.status_valid
    assert_includes result.get_msgs, 'El total de débitos debe ser igual al total de créditos.'
    assert_equal false, asiento.is_validated
  end

  test 'rechaza importes menores a media millonésima que persisten como cero' do
    asiento = CabezaAsientoContable.new
    lines = [
      DetalleAsientoContable.new(valor_debito: '0.0000004'),
      DetalleAsientoContable.new(valor_credito: '0.0000003')
    ]

    result = asiento.validate_detalles_amount(lines)

    assert_not result.status_valid
    assert result.get_msgs.any? { |mensaje| mensaje.include?('mayor que cero') }
    assert_equal false, asiento.is_validated
  end

  test 'rechaza una línea con débito y crédito simultáneos o sin importe' do
    [Line.new(10, 10), Line.new(nil, nil)].each do |line|
      asiento = CabezaAsientoContable.new(is_validated: true)

      result = asiento.validate_detalles_amount([line])

      assert_not result.status_valid
      assert_includes result.get_msgs.first, 'débito o crédito'
      assert_equal false, asiento.is_validated
    end
  end

  test 'rechaza importes no numéricos, no positivos y no balanceados' do
    invalid_lines = [
      [Line.new('abc', nil), 'número mayor que cero'],
      [Line.new(0, nil), 'número mayor que cero'],
      [Line.new(-1, nil), 'número mayor que cero'],
      [Line.new(10, nil), 'total de débitos debe ser igual']
    ]

    invalid_lines.each do |line, expected_message|
      asiento = CabezaAsientoContable.new(is_validated: true)

      result = asiento.validate_detalles_amount([line])

      assert_not result.status_valid
      assert result.get_msgs.any? { |message| message.include?(expected_message) }
      assert_equal false, asiento.is_validated
    end
  end
end
