require 'test_helper'
require_relative '../support/cobros_helper'

# Sin fixtures ni transacciones de prueba: la anulación concurrente necesita transacciones y conexiones reales.
class AnulacionReciboTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup { crear_base_cobros(balance_cliente: 100_000.0, balances_facturas: [100_000.0, 50_000.0]) }
  teardown { limpiar_cobros }

  def detalle(factura, deposito, mora = 0)
    { cabecera_factura_id: factura.id, deposito: deposito, mora: mora, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }
  end

  def cobrar(*detalles)
    res = RecibosIngreso.create_update_recibo(payload_recibo(detalles), true)
    assert res.status_valid, res.get_msgs.inspect
    RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last
  end

  def anular(recibo, tipo = 'by_id', id = nil)
    RecibosIngreso.revertirRecibo({ 'tipo' => tipo, 'id' => (id || recibo.id).to_s })
  end

  def estado
    [@facturas.map { |f| f.reload.balance }, @cliente.reload.balance, RecibosIngreso.where(cliente_id: @cliente.id).count,
     DetalleRecibo.where(cabecera_factura_id: @facturas.map(&:id)).pluck(:id, :is_ultimo).sort]
  end

  test 'T29 anular un cobro con mora restaura exactamente el capital (100,000.00, nunca 100,500)' do
    recibo = cobrar(detalle(@facturas[0], 10_000, 500))
    assert_equal 90_000.0, @cliente.reload.balance
    res = anular(recibo)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 100_000.0, @cliente.reload.balance
    assert_equal 100_000.0, @facturas[0].reload.balance
    assert_nil RecibosIngreso.find_by(id: recibo.id)
    assert_equal 0, DetalleRecibo.where(recibos_ingreso_id: recibo.id).count
    assert_equal 0, MetodoDePago.where(metodo_de_pago_able_type: 'RecibosIngreso', metodo_de_pago_able_id: recibo.id).count
  end

  test 'T29b decimales exactos al anular (sin ruido binario)' do
    @facturas[0].update_columns(balance: 10.3)
    @cliente.update_columns(balance: 10.3)
    recibo = cobrar(detalle(@facturas[0], 0.1, 0.05))
    assert_equal 10.2, @cliente.reload.balance
    assert anular(recibo).status_valid
    assert_equal [10.3, 10.3], [@cliente.reload.balance, @facturas[0].reload.balance]
  end

  test 'T30 anular un recibo solo de mora no cambia el capital del cliente' do
    recibo = cobrar(detalle(@facturas[0], 0, 25.5))
    assert_equal 100_000.0, @cliente.reload.balance
    res = anular(recibo)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal [100_000.0, 100_000.0], [@cliente.reload.balance, @facturas[0].reload.balance]
    assert_nil RecibosIngreso.find_by(id: recibo.id)
  end

  test 'T31 anular un recibo con varias facturas restaura todas y el cliente' do
    recibo = cobrar(detalle(@facturas[0], 1000, 10), detalle(@facturas[1], 50_000, 0))
    assert_equal [99_000.0, 0], @facturas.map { |f| f.reload.balance }
    assert @facturas[1].pagada
    assert_equal 49_000.0, @cliente.reload.balance
    assert anular(recibo).status_valid
    assert_equal [100_000.0, 50_000.0], @facturas.map { |f| f.reload.balance }
    refute @facturas[1].pagada
    assert_nil @facturas[1].fecha_completada
    assert_equal 100_000.0, @cliente.reload.balance
  end

  test 'anular por factura revierte el ultimo recibo y el recibo previo vuelve a ser el ultimo' do
    r1 = cobrar(detalle(@facturas[0], 1000))
    r2 = cobrar(detalle(@facturas[0], 2000))
    assert_equal [true], DetalleRecibo.where(recibos_ingreso_id: r2.id).pluck(:is_ultimo)
    assert_equal [false], DetalleRecibo.where(recibos_ingreso_id: r1.id).pluck(:is_ultimo)

    res = anular(r2, 'by_factura', @facturas[0].id)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal [true], DetalleRecibo.where(recibos_ingreso_id: r1.id).pluck(:is_ultimo)
    assert_equal [99_000.0, 99_000.0], [@facturas[0].reload.balance, @cliente.reload.balance]

    assert anular(r1).status_valid
    assert_equal [100_000.0, 100_000.0], [@facturas[0].reload.balance, @cliente.reload.balance]
  end

  test 'T49 un recibo con movimientos posteriores es rechazado sin eliminar nada' do
    r1 = cobrar(detalle(@facturas[0], 1000), detalle(@facturas[1], 500))
    cobrar(detalle(@facturas[1], 700))
    antes = estado
    [anular(r1), anular(r1, 'by_factura', @facturas[0].id)].each do |res|
      refute res.status_valid
      assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    end
    assert_match(/recibos mas recientes/, anular(r1).get_msgs.join(' '))
    assert_equal antes, estado
  end

  test 'T40 un fallo en el segundo detalle revierte toda la anulacion' do
    recibo = cobrar(detalle(@facturas[0], 1000, 5), detalle(@facturas[1], 500))
    antes = estado
    original = RecibosIngreso.method(:revertirReciboDetalle)
    contador = 0
    RecibosIngreso.singleton_class.send(:define_method, :revertirReciboDetalle) do |det, rec|
      contador += 1
      raise 'fallo simulado' if contador == 2
      original.call(det, rec)
    end
    begin
      assert_raises(RuntimeError) { anular(recibo) }
    ensure
      RecibosIngreso.singleton_class.send(:define_method, :revertirReciboDetalle, original)
    end
    assert_equal antes, estado
    assert RecibosIngreso.exists?(recibo.id)
  end

  test 'T40b un error controlado en el segundo detalle tambien revierte todo' do
    recibo = cobrar(detalle(@facturas[0], 1000), detalle(@facturas[1], 500))
    antes = estado
    original = RecibosIngreso.method(:revertirReciboDetalle)
    contador = 0
    RecibosIngreso.singleton_class.send(:define_method, :revertirReciboDetalle) do |det, rec|
      contador += 1
      next original.call(det, rec) unless contador == 2

      Response.new.tap { |r| r.add_msg('falla'); r.set_status(HTTP_STATUS_CODE[:conflict]) }
    end
    begin
      refute anular(recibo).status_valid
    ensure
      RecibosIngreso.singleton_class.send(:define_method, :revertirReciboDetalle, original)
    end
    assert_equal antes, estado
  end

  test 'T41 doble anulacion secuencial: la segunda es rechazada y no restaura de mas' do
    recibo = cobrar(detalle(@facturas[0], 10_000, 500))
    assert anular(recibo).status_valid
    segunda = anular(recibo)
    refute segunda.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], segunda.get_status
    assert_equal [100_000.0, 100_000.0], [@cliente.reload.balance, @facturas[0].reload.balance]
  end

  test 'T41b doble anulacion concurrente: solo una revierte' do
    recibo = cobrar(detalle(@facturas[0], 10_000, 500))
    barrera = Queue.new
    resultados = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:current_user] = { id: @user.id }
          barrera.pop
          anular(recibo)
        end
      end
    end.tap { 2.times { barrera << :go } }.map(&:value)

    assert_equal 1, resultados.count(&:status_valid)
    assert_equal [100_000.0, 100_000.0], [@cliente.reload.balance, @facturas[0].reload.balance]
    assert_nil RecibosIngreso.find_by(id: recibo.id)
  end

  # Cobro y anulación concurrentes sobre el mismo cliente y facturas. Con pausas entre locks se fuerza el entrelazado;
  # el hilo que tenga Thread.current[:orden_inverso] bloquea factura -> cliente (el orden previo de la anulación).
  # `primero` (:anulacion o :cobro) fija el orden de llegada: el otro hilo arranca 0.1 s despues y queda esperando el lock del
  # cliente que el primero mantiene 0.3 s en el hook, de modo que el resultado es determinista.
  def correr_cobro_vs_anulacion(primero: nil)
    recibo = cobrar(detalle(@facturas[0], 1000), detalle(@facturas[1], 500))
    original = RecibosIngreso.method(:bloquear_clientes_y_facturas)
    RecibosIngreso.singleton_class.send(:define_method, :bloquear_clientes_y_facturas) do |cliente_id, factura_ids|
      if Thread.current[:orden_inverso]
        CabeceraFactura.where(id: factura_ids.uniq.sort).order(:id).lock.pluck(:id)
        sleep 0.3
        Cliente.where(id: cliente_id).lock.pluck(:id)
      else
        Cliente.where(id: cliente_id).lock.pluck(:id)
        sleep 0.3
        CabeceraFactura.where(id: factura_ids.uniq.sort).order(:id).lock.pluck(:id)
      end
    end
    barrera = Queue.new
    hilos = [
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:current_user] = { id: @user.id }
          barrera.pop
          sleep 0.1 if primero == :cobro
          begin
            anular(recibo)
          rescue ActiveRecord::Deadlocked => error
            error
          end
        end
      end,
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:current_user] = { id: @user.id }
          barrera.pop
          sleep 0.1 if primero == :anulacion
          begin
            RecibosIngreso.create_update_recibo(payload_recibo([detalle(@facturas[0], 100), detalle(@facturas[1], 50)]), true)
          rescue ActiveRecord::Deadlocked => error
            error
          end
        end
      end
    ]
    2.times { barrera << :go }
    hilos.map(&:value)
  ensure
    RecibosIngreso.singleton_class.send(:define_method, :bloquear_clientes_y_facturas, original)
  end

  test 'cobro y anulacion concurrentes, la anulacion llega primero: sin deadlock; el cobro ve un balance distinto' do
    anulacion, cobro = correr_cobro_vs_anulacion(primero: :anulacion)
    refute_match(/otro proceso/, (anulacion.get_msgs + cobro.get_msgs).join(' '))
    assert anulacion.status_valid, anulacion.get_msgs.inspect
    refute cobro.status_valid
    assert_equal 'balance_cambiado', cobro.get_data[:codigo]
    assert_equal [[100_000.0, 50_000.0], 100_000.0], [@facturas.map { |f| f.reload.balance }, @cliente.reload.balance]
  end

  test 'cobro y anulacion concurrentes, el cobro llega primero: sin deadlock; el recibo ya tiene movimientos posteriores' do
    anulacion, cobro = correr_cobro_vs_anulacion(primero: :cobro)
    refute_match(/otro proceso/, (anulacion.get_msgs + cobro.get_msgs).join(' '))
    assert cobro.status_valid, cobro.get_msgs.inspect
    refute anulacion.status_valid
    assert_match(/recibos mas recientes/, anulacion.get_msgs.join(' '))
    assert_equal [[98_900.0, 49_450.0], 98_350.0], [@facturas.map { |f| f.reload.balance }, @cliente.reload.balance]
  end

  test 'control negativo: con orden inverso (factura antes que cliente) la prueba detecta el deadlock' do
    Thread.report_on_exception = false
    # El hilo de anulación usa el orden inverso: se marca el flag en su variable de hilo antes de entrar.
    anular_original = method(:anular)
    define_singleton_method(:anular) do |recibo, *resto|
      Thread.current[:orden_inverso] = true
      anular_original.call(recibo, *resto)
    end
    resultados = correr_cobro_vs_anulacion
    # Víctima del deadlock: o el cobro (excepción sin controlar, comportamiento previo) o la anulación (error controlado).
    deadlock = resultados.any? { |r| r.is_a?(ActiveRecord::Deadlocked) || (r.is_a?(Response) && !r.status_valid && r.get_msgs.join(' ') =~ /otro proceso/) }
    assert deadlock, 'con orden inverso debía producirse un deadlock'
  ensure
    Thread.report_on_exception = true
  end
end
