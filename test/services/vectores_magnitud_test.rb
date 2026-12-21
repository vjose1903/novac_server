require 'test_helper'
require_relative '../support/cobros_helper'

# Vectores de magnitud donde la aritmetica Float da un centavo distinto del exacto (BigDecimal, half-up al final): montos de hasta 9 digitos
# con centavos y moras que caen exactamente en .005. Los esperados se calcularon con Rational/BigDecimal (no con Float) y se verifican
# aqui tambien de forma independiente con Rational.
class VectoresMagnitudTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  teardown { limpiar_cobros }

  # [balance, porcentaje, vencimiento, fecha_calculo, dias, dias_mes, mora exacta, resultado que daria Float]
  VECTORES = [
    ['34.16',        1,   '2027-02-01', '2027-02-26', 25, 28, '0.31',       '0.30'],       # 0.305 exacto
    ['0.58',         1,   '2028-02-01', '2028-02-26', 25, 29, '0.01',       '0.00'],       # 0.005 exacto
    ['1234560.88',   1,   '2027-02-01', '2027-02-26', 25, 28, '11022.87',   '11022.86'],   # 11022.865 exacto
    ['123456807.6',  1.5, '2027-02-01', '2027-02-11', 10, 28, '661375.76',  '661375.75'],  # 9 digitos, 661375.755 exacto
    ['123456800.6',  1.5, '2027-02-01', '2027-02-21', 20, 28, '1322751.44', '1322751.43'],
  ].freeze

  def exacto(balance, pct, dias, dias_mes)
    (Rational(balance) * Rational(pct.to_s) * dias / (100 * dias_mes) * 100 + Rational(1, 2)).floor / Rational(100)
  end

  VECTORES.each do |balance, pct, venc, calculo, dias, dias_mes, esperado, float|
    test "mora exacta #{balance} al #{pct}% (#{dias}/#{dias_mes}): #{esperado} y no #{float}" do
      assert_equal Rational(esperado), exacto(balance, pct, dias, dias_mes), 'el esperado del vector debe coincidir con el calculo racional'
      r = MoraCalculator.call(balance: balance, fecha_vencimiento: venc, porcentaje: pct, fecha_calculo: calculo)
      assert_equal [dias, dias_mes], [r.dias_retraso, r.dias_mes]
      assert_equal BigDecimal(esperado), r.mora
      assert_equal BigDecimal(esperado), r.mora_generada
      refute_equal BigDecimal(float), r.mora
    end
  end

  test 'el balance como Float (columna float) produce el mismo resultado exacto que como texto' do
    r = MoraCalculator.call(balance: 123_456_807.6, fecha_vencimiento: '2027-02-01', porcentaje: 1.5, fecha_calculo: '2027-02-11')
    assert_equal BigDecimal('661375.76'), r.mora
  end

  # Anulacion con balances de 9 digitos y centavos: 123456789.01 + 0.01 en Float da 123456789.02000001.
  test 'anular un cobro devuelve el capital exacto a factura y cliente con 9 digitos y centavos' do
    crear_base_cobros(balance_cliente: 123_456_789.02, balances_facturas: [123_456_789.02])
    detalle = { cabecera_factura_id: @facturas[0].id, deposito: 0.01, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }
    res = RecibosIngreso.create_update_recibo(payload_recibo([detalle]), true)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal [123_456_789.01, 123_456_789.01], [@facturas[0].reload.balance, @cliente.reload.balance]

    recibo = RecibosIngreso.where(cliente_id: @cliente.id).first
    anulado = RecibosIngreso.revertirRecibo({ 'tipo' => 'by_id', 'id' => recibo.id.to_s })
    assert anulado.status_valid, anulado.get_msgs.inspect
    assert_equal 123_456_789.02, @facturas[0].reload.balance
    assert_equal 123_456_789.02, @cliente.reload.balance
  end
end
