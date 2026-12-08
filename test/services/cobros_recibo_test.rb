require 'test_helper'
require_relative '../support/cobros_helper'

# Sin fixtures ni transacciones de prueba: los cobros concurrentes necesitan transacciones y conexiones reales.
class CobrosReciboTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup { crear_base_cobros(balance_cliente: 1000.0, balances_facturas: [1000.0, 500.0]) }
  teardown { limpiar_cobros }

  def detalle(factura, deposito, mora = 0)
    { cabecera_factura_id: factura.id, deposito: deposito, mora: mora, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }
  end

  def estado
    [@facturas.map { |f| f.reload.balance }, @cliente.reload.balance, RecibosIngreso.where(cliente_id: @cliente.id).count, DetalleRecibo.where(cabecera_factura_id: @facturas.map(&:id)).count]
  end

  test 'cobro valido descuenta solo capital de factura y cliente con decimales exactos' do
    @facturas[0].update_columns(balance: 10.3)
    @cliente.update_columns(balance: 10.3)
    res = RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], 0.1, 0.05)]), true)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 10.2, @facturas[0].reload.balance
    assert_equal 10.2, @cliente.reload.balance
    assert_equal 1, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).count
    detalle_guardado = DetalleRecibo.find_by(cabecera_factura_id: @facturas[0].id)
    assert_equal [0.1, 0.05, 10.3, 10.2], [detalle_guardado.deposito, detalle_guardado.mora, detalle_guardado.balance_anterior_factura, detalle_guardado.balance_factura]
  end

  test 'solo mora no reduce capital de factura ni cliente' do
    res = RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], 0, 25.5)]), true)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal [1000.0, 1000.0], [@facturas[0].reload.balance, @cliente.reload.balance]
  end

  test 'T33 deposito negativo es rechazado con 409 y no cambia nada' do
    antes = estado
    res = RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], -10, 20)], total: 10), true)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_equal antes, estado
  end

  test 'mora negativa, nula o no numerica es rechazada' do
    antes = estado
    [-1, nil, 'abc', 'NaN', 'Infinity'].each do |mora|
      res = RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], 10, mora)], total: 10), true)
      refute res.status_valid, "mora #{mora.inspect} debió rechazarse"
    end
    [nil, '', 'NaN', 'Infinity'].each do |dep|
      res = RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], dep, 5)], total: 5), true)
      refute res.status_valid, "deposito #{dep.inspect} debió rechazarse"
    end
    assert_equal antes, estado
  end

  test 'T35 capital mayor que el balance es rechazado con 409 y no cambia nada' do
    antes = estado
    res = RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], 1000.01, 0)]), true)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_match(/mayor que el balance/, res.get_msgs.join(' '))
    assert_equal antes, estado
  end

  test 'capital igual al balance salda la factura' do
    res = RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[1], 500)]), true)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 0, @facturas[1].reload.balance
    assert @facturas[1].pagada
    assert_equal 500.0, @cliente.reload.balance
  end

  test 'T39 un fallo en el segundo detalle revierte todo el recibo' do
    antes = estado
    res = RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], 100), detalle(@facturas[1], 900)]), true)
    refute res.status_valid
    assert_equal antes, estado
    assert_equal [1000.0, 500.0], @facturas.map { |f| f.reload.balance }
  end

  test 'T39b una excepcion despues de guardar detalles revierte facturas, cliente, recibo y detalles' do
    antes = estado
    RecibosIngreso.singleton_class.send(:define_method, :updateSecuencias) { |_tipo| raise 'fallo simulado' }
    begin
      assert_raises(RuntimeError) { RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], 100), detalle(@facturas[1], 50)]), true) }
    ensure
      RecibosIngreso.singleton_class.send(:remove_method, :updateSecuencias)
    end
    assert_equal antes, estado
  end

  test 'T38 dos cobros concurrentes de la misma factura no sobreaplican' do
    barrera = Queue.new
    resultados = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:current_user] = { id: @user.id }
          barrera.pop
          RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], 700)]), true)
        end
      end
    end.tap { 2.times { barrera << :go } }.map(&:value)

    assert_equal 1, resultados.count(&:status_valid)
    assert_equal 300.0, @facturas[0].reload.balance
    assert_equal 300.0, @cliente.reload.balance
    assert_equal 1, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).count
    perdedor = resultados.find { |r| !r.status_valid }
    assert_equal HTTP_STATUS_CODE[:conflict], perdedor.get_status
  end

  test 'T38b cobros concurrentes sobre facturas en distinto orden no producen deadlock ni doble aplicacion' do
    barrera = Queue.new
    ordenes = [[0, 1], [1, 0]]
    resultados = ordenes.map do |orden|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:current_user] = { id: @user.id }
          barrera.pop
          RecibosIngreso.create_update_recibo(payload_recibo(orden.map { |i| detalle(@facturas[i], 100) }), true)
        end
      end
    end.tap { 2.times { barrera << :go } }.map(&:value)

    # Ambos parten del mismo balance visto: solo uno se aplica y el otro recibe una discrepancia controlada (sin deadlock).
    assert_equal 1, resultados.count(&:status_valid), resultados.map(&:get_msgs).inspect
    perdedor = resultados.find { |r| !r.status_valid }
    assert_equal HTTP_STATUS_CODE[:conflict], perdedor.get_status
    assert_equal 'balance_cambiado', perdedor.get_data[:codigo]
    assert_equal [900.0, 400.0], @facturas.map { |f| f.reload.balance }
    assert_equal 800.0, @cliente.reload.balance
  end
end
