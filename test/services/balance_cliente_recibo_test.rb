require 'test_helper'
require_relative '../support/cobros_helper'

# balance_cliente del recibo: lo calcula el servidor en la transaccion del cobro (balance persistido del cliente tras aplicar el
# capital). El valor que envie el cliente se ignora. Sin fixtures; transacciones y conexiones reales.
class BalanceClienteReciboTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup { crear_base_cobros(balance_cliente: 1000.0, balances_facturas: [1000.0, 500.0]) }
  teardown do
    if @otro
      DetalleRecibo.where(cabecera_factura_id: @otra_factura.id).delete_all
      RecibosIngreso.where(cliente_id: @otro.id).delete_all
      CabeceraFactura.where(id: @otra_factura.id).delete_all
      Cliente.where(id: @otro.id).delete_all
    end
    limpiar_cobros
  end

  def detalle(factura, deposito, mora = 0, extra = {})
    { cabecera_factura_id: factura.id, deposito: deposito, mora: mora, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }.merge(extra)
  end

  def cobrar(detalles, balance_enviado = 0, **opciones)
    payload = payload_recibo(detalles, **opciones)
    balance_enviado == :ausente ? payload.delete(:balance_cliente) : payload[:balance_cliente] = balance_enviado
    RecibosIngreso.create_update_recibo(payload, true)
  end

  def confirmado(res)
    res.get_data[:recibo][:balance_cliente]
  end

  def persistido
    RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last.balance_cliente
  end

  def assert_coherente(res, esperado)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal esperado, @cliente.reload.balance, 'balance real del cliente'
    assert_equal esperado, persistido, 'balance_cliente persistido'
    assert_equal esperado, confirmado(res), 'balance_cliente de la respuesta'
  end

  test 'solo capital: el balance del recibo es el del cliente tras descontar el capital' do
    assert_coherente cobrar([detalle(@facturas[0], 100)], 12_345.67), 900.0
  end

  test 'solo mora: el capital no cambia, por lo que el balance del cliente tampoco' do
    assert_coherente cobrar([detalle(@facturas[0], 0, 25)], 0), 1000.0
  end

  test 'capital y mora: la mora no se resta del balance del cliente' do
    assert_coherente cobrar([detalle(@facturas[0], 100, 30)], 0), 900.0
  end

  test 'varias facturas: descuenta la suma del capital aplicado' do
    assert_coherente cobrar([detalle(@facturas[0], 100, 5), detalle(@facturas[1], 50, 2)], 0), 850.0
  end

  test 'pago total de una factura y pago parcial de otra' do
    assert_coherente cobrar([detalle(@facturas[0], 400), detalle(@facturas[1], 500, 0, pago_total: true)], 0), 100.0
  end

  test 'el cliente salda todo: balance cero' do
    assert_coherente cobrar([detalle(@facturas[0], 1000, 0, pago_total: true)], 777), 0.0
  end

  test 'valores manipulados o ausentes enviados por el cliente se ignoran' do
    [-5, 99_999_999_999, 'abc', nil, '', [], { a: 1 }, 1e308, :ausente].each_with_index do |valor, i|
      res = cobrar([detalle(@facturas[0], 10)], valor)
      assert_coherente res, 990.0 - (i * 10)
    end
  end

  test 'balance obsoleto del cliente: se usa el persistido, no el visto por el cliente' do
    @cliente.update_columns(balance: 700.0)
    res = cobrar([detalle(@facturas[0], 100)], 1000.0 - 100)
    assert_coherente res, 600.0
  end

  test 'centavos exactos sin deriva de coma flotante' do
    @facturas[0].update_columns(balance: 10.3)
    @cliente.update_columns(balance: 10.3)
    assert_coherente cobrar([detalle(@facturas[0], 0.1, 0.05)], 0), 10.2
  end

  test 'truncado a 2 decimales igual que Cliente.nuevo_balance_cliente' do
    @cliente.update_columns(balance: 10.005)
    @facturas[0].update_columns(balance: 10.0)
    res = cobrar([detalle(@facturas[0], 0.01)], 0)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 9.99, persistido
    assert_equal @cliente.reload.balance, persistido
    assert_equal Cliente.nuevo_balance_cliente(10.005, 0.01, '-'), persistido
  end

  test 'factura menor a RD$1 tras el cobro: el perdon es solo de la factura, el balance del cliente sigue siendo el persistido' do
    @facturas[0].update_columns(balance: 100.5)
    res = cobrar([detalle(@facturas[0], 100)], 0)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 0.0, @facturas[0].reload.balance
    assert_equal 900.0, @cliente.reload.balance
    assert_equal 900.0, persistido
    assert_equal 900.0, confirmado(res)
  end

  test 'caso permanente 191.03: la mora no altera el balance del cliente' do
    @facturas[0].update_columns(balance: 49_350.0)
    @cliente.update_columns(balance: 49_350.0)
    res = cobrar([detalle(@facturas[0], 49_350, 191.03, pago_total: true)], 0)
    assert_coherente res, 0.0
  end

  test 'cobros secuenciales del mismo cliente encadenan el balance confirmado' do
    r1 = cobrar([detalle(@facturas[0], 100)], 0)
    r2 = cobrar([detalle(@facturas[1], 50)], 0)
    assert_equal [900.0, 850.0], [confirmado(r1), confirmado(r2)]
    assert_equal 850.0, @cliente.reload.balance
  end

  test 'dos cobros concurrentes del mismo cliente (facturas distintas) quedan serializados con valores finales coherentes' do
    barrera = Queue.new
    resultados = [[@facturas[0], 100], [@facturas[1], 50]].map do |factura, monto|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:current_user] = { id: @user.id }
          barrera.pop
          RecibosIngreso.create_update_recibo(payload_recibo([detalle(factura, monto)]), true)
        end
      end
    end.tap { 2.times { barrera << :go } }.map(&:value)

    assert resultados.all?(&:status_valid), resultados.map(&:get_msgs).inspect
    confirmados = resultados.map { |r| confirmado(r) }
    # Serializados: el primero en entrar ve 900 (si pago 100) o 950 (si pago 50); el segundo ve siempre el final 850.
    assert_includes [[850.0, 900.0], [850.0, 950.0]], confirmados.sort
    assert_equal 850.0, @cliente.reload.balance
    assert_equal confirmados.sort, RecibosIngreso.where(cliente_id: @cliente.id).pluck(:balance_cliente).sort
  end

  test 'cobros de clientes distintos no se mezclan' do
    @otro = registrar(Cliente.new(nombre: 'Otro', apellido: 'Cliente', telefono: '8090000002', sexo: 'M', direccion: 'x', balance: 300.0, limite_credito: 30, maximo_credito: 100_000, vendedor_id: @cliente.vendedor_id, estado: true))
    @otra_factura = registrar(CabeceraFactura.new(tipo_factura_id: @tipo_factura.id, user_id: @user.id, cliente_id: @otro.id, balance: 300.0, total_factura: 300.0, estado: true, pagada: false, tipo: 'venta'))
    r1 = cobrar([detalle(@facturas[0], 100)], 0)
    payload = payload_recibo([detalle(@otra_factura, 40)]).merge(cliente_id: @otro.id, balance_cliente: 999)
    r2 = RecibosIngreso.create_update_recibo(payload, true)
    assert r2.status_valid, r2.get_msgs.inspect
    assert_equal [900.0, 260.0], [confirmado(r1), confirmado(r2)]
    assert_equal [900.0, 260.0], [@cliente.reload.balance, @otro.reload.balance]
  end

  test 'fallo posterior revierte todo, incluido el recibo con su balance_cliente' do
    RecibosIngreso.singleton_class.send(:define_method, :updateSecuencias) { |_tipo| raise 'fallo simulado' }
    begin
      assert_raises(RuntimeError) { cobrar([detalle(@facturas[0], 100)], 0) }
    ensure
      RecibosIngreso.singleton_class.send(:remove_method, :updateSecuencias)
    end
    assert_equal 1000.0, @cliente.reload.balance
    assert_equal 0, RecibosIngreso.where(cliente_id: @cliente.id).count
  end

  test 'cobro rechazado por el validador no persiste recibo ni balance' do
    res = cobrar([detalle(@facturas[0], 5000)], 0)
    assert_not res.status_valid
    assert_equal 1000.0, @cliente.reload.balance
    assert_equal 0, RecibosIngreso.where(cliente_id: @cliente.id).count
  end
end
