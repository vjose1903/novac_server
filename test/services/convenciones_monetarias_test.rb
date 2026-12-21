require 'test_helper'
require_relative '../support/cobros_helper'

# Pruebas de CARACTERIZACION de las convenciones monetarias vigentes (ver docs/convenciones-monetarias.md). Los esperados salen de
# ejecutar el codigo existente, no de una regla nueva: si alguien cambia una convencion (truncate -> round, half-up -> truncate, umbral
# de RD$1), estos tests deben fallar. No definen cual convencion es la correcta.
class ConvencionesMonetariasTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  VALORES = %w[0.001 0.005 0.009 0.010 0.495 0.995 1.005 10.125 100.999].freeze
  # valor => [truncado a 2 dec (balance del cliente), half-up a 2 dec (factura, mora, importes)]
  ESPERADO = {
    '0.001' => [0.0, 0.0], '0.005' => [0.0, 0.01], '0.009' => [0.0, 0.01], '0.010' => [0.01, 0.01], '0.495' => [0.49, 0.5],
    '0.995' => [0.99, 1.0], '1.005' => [1.0, 1.01], '10.125' => [10.12, 10.13], '100.999' => [100.99, 101.0]
  }.freeze

  setup { crear_base_cobros(balance_cliente: 1000.0, balances_facturas: [1000.0]) }
  teardown { limpiar_cobros }

  test 'balance del cliente: TRUNCA a 2 decimales (convencion existente) tanto en suma como en resta' do
    VALORES.each do |v|
      assert_equal ESPERADO[v][0], Cliente.nuevo_balance_cliente(0, v, '+'), "0 + #{v}"
      assert_equal ESPERADO[v][0], Cliente.nuevo_balance_cliente(v, 0, '+'), "#{v} + 0"
      assert_equal ESPERADO[v][0], Cliente.nuevo_balance_cliente(v.to_f, 0, '-'), "#{v} - 0"
    end
    assert_equal 9.99, Cliente.nuevo_balance_cliente(10, '0.005', '-') # 9.995 -> 9.99 (no 10.00)
  end

  test 'balance de factura por notas: half-up a 2 decimales (convencion existente)' do
    VALORES.each { |v| assert_equal ESPERADO[v][1], CabeceraFactura.aplicar_monto_a_balance(0, v, '+'), v }
    assert_equal 10.0, CabeceraFactura.aplicar_monto_a_balance(10.005, 0.005, '-') # 10.00
  end

  test 'importes normalizados del cobro (monto_decimal): half-up y nil si no es finito' do
    VALORES.each { |v| assert_equal ESPERADO[v][1], DetalleRecibo.monto_decimal(v).to_f, v }
    assert_nil DetalleRecibo.monto_decimal('abc')
  end

  test 'mora: half-up a 2 decimales solo al final (balance = valor, pct 100, 31 dias de 31)' do
    VALORES.each do |v|
      mora = MoraCalculator.call(balance: v, fecha_vencimiento: '2026-11-30', porcentaje: 100, fecha_calculo: '2026-12-31').mora
      assert_equal ESPERADO[v][1], mora.to_f, v
    end
  end

  test 'mora: el resultado de half-up no se convierte en truncado en el limite .005 (balance 0.005 y 1.005)' do
    [['0.005', 0.01], ['1.005', 1.01], ['10.125', 10.13]].each do |v, esperado|
      assert_equal esperado, MoraCalculator.call(balance: v, fecha_vencimiento: '2026-11-30', porcentaje: 100, fecha_calculo: '2026-12-31').mora.to_f
    end
  end

  test 'convenciones distintas coinciden con 2 decimales y difieren solo con mas de 2 (clasificacion: convencion existente)' do
    ['0.00', '0.01', '0.50', '0.99', '1.00', '1.01', '12345.67'].each do |v|
      assert_equal Cliente.nuevo_balance_cliente(0, v, '+'), CabeceraFactura.aplicar_monto_a_balance(0, v, '+'), v
    end
    diferentes = VALORES.reject { |v| ESPERADO[v][0] == ESPERADO[v][1] }
    assert_equal %w[0.005 0.009 0.495 0.995 1.005 10.125 100.999], diferentes
  end

  test 'el cobro rechaza importes con mas de 2 decimales (no los redondea ni trunca)' do
    antes = [@facturas[0].reload.balance, @cliente.reload.balance]
    ['0.005', '10.125', '100.999'].each do |v|
      res = RecibosIngreso.create_update_recibo(payload_recibo([{ cabecera_factura_id: @facturas[0].id, deposito: v, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }]), true)
      assert_not res.status_valid, "se acepto #{v}"
    end
    assert_equal antes, [@facturas[0].reload.balance, @cliente.reload.balance]
    assert_equal 0, RecibosIngreso.where(cliente_id: @cliente.id).count
  end

  test 'tolerancia: residuo de la factura < RD$1 se perdona (balance 0 y pagada); >= 1 permanece. El cliente descuenta solo el capital' do
    { '0.00' => 0.0, '0.01' => 0.0, '0.50' => 0.0, '0.99' => 0.0, '1.00' => 1.0, '1.01' => 1.01 }.each do |residuo, factura_final|
      @facturas[0].update_columns(balance: 100 + residuo.to_f, pagada: false)
      @cliente.update_columns(balance: 1000.0)
      res = RecibosIngreso.create_update_recibo(payload_recibo([{ cabecera_factura_id: @facturas[0].id, deposito: 100, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }]), true)
      assert res.status_valid, "#{residuo}: #{res.get_msgs.inspect}"
      @facturas[0].reload
      assert_equal factura_final, @facturas[0].balance, "factura con residuo #{residuo}"
      assert_equal factura_final.zero?, @facturas[0].pagada, "pagada con residuo #{residuo}"
      assert_equal 900.0, @cliente.reload.balance, "cliente con residuo #{residuo}"
      # anular restituye capital + residuo perdonado (balance original exacto)
      assert RecibosIngreso.revertirRecibo({ 'tipo' => 'by_id', 'id' => RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last.id.to_s }).status_valid
      assert_equal [(100 + residuo.to_f).round(2), 1000.0], [@facturas[0].reload.balance, @cliente.reload.balance], "anulacion con residuo #{residuo}"
    end
  end

  test 'totales del recibo: bruto, mora y total se guardan tal como los valida el servidor (2 decimales, sumas exactas)' do
    @facturas[0].update_columns(balance: 1000.0)
    detalles = [{ cabecera_factura_id: @facturas[0].id, deposito: 0.1, mora: 0.2, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }]
    res = RecibosIngreso.create_update_recibo(payload_recibo(detalles), true)
    assert res.status_valid, res.get_msgs.inspect
    recibo = RecibosIngreso.where(cliente_id: @cliente.id).last
    assert_equal [0.1, 0.2, 0.3], [recibo.bruto, recibo.mora, recibo.total]
  end

  test 'payFactura con balance legado de mas de 2 decimales: half-up de round(2) (499.995 -> 500.0; 500.005 - 0.01 -> 500.0)' do
    [[499.995, 0, 500.0], [500.005, 0.01, 500.0], [10.125, 0, 10.13]].each do |balance, deposito, esperado|
      @facturas[0].update_columns(balance: balance, pagada: false)
      res = CabeceraFactura.payFactura(@facturas[0].id, { 'deposito' => deposito }, false)
      assert res.status_valid, res.get_msgs.inspect
      assert_equal esperado, @facturas[0].reload.balance, "balance #{balance} - #{deposito}"
    end
  end

  test 'anulacion con balance legado de mas de 2 decimales: round(2) half-up (distingue de truncate)' do
    detalle = { cabecera_factura_id: @facturas[0].id, deposito: 100, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }
    assert RecibosIngreso.create_update_recibo(payload_recibo([detalle]), true).status_valid
    @facturas[0].update_columns(balance: 899.995) # balance legado con 3 decimales: 899.995 + 100 = 999.995
    recibo = RecibosIngreso.where(cliente_id: @cliente.id).last
    res = RecibosIngreso.revertirRecibo({ 'tipo' => 'by_id', 'id' => recibo.id.to_s })
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 1000.0, @facturas[0].reload.balance # half-up; truncate daria 999.99
  end
end
