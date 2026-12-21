require 'test_helper'
require_relative '../support/cobros_helper'

# Orden de locks del cobro (cliente -> facturas ascendentes por id -> secuencia del recibo) verificado de forma DETERMINISTA,
# sin depender de la suerte de una carrera: (1) por las sentencias SELECT ... FOR UPDATE emitidas y (2) con una segunda conexion
# real que retiene el lock del cliente y comprueba que el cobro espera ahi SIN haber bloqueado todavia ninguna factura.
# Sin fixtures; transacciones y conexiones reales.
class OrdenLocksCobroTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup { crear_base_cobros(balance_cliente: 1500.0, balances_facturas: [1000.0, 500.0, 300.0]) }
  teardown { limpiar_cobros }

  def detalle(factura, deposito)
    { cabecera_factura_id: factura.id, deposito: deposito, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }
  end

  # Sentencias SELECT ... FOR UPDATE emitidas por ESTE hilo mientras corre el bloque.
  def locks_emitidos
    hilo = Thread.current
    sqls = []
    suscriptor = lambda do |*, payload|
      next unless Thread.current == hilo && payload[:sql] =~ /\ASELECT .* FOR UPDATE/m

      binds = payload[:type_casted_binds]
      binds = binds.call if binds.respond_to?(:call)
      # La sentencia es preparada ($1, $2...): se sustituyen por sus valores para poder leer el orden de los ids.
      sqls << payload[:sql].gsub(/\$(\d+)/) { binds[Regexp.last_match(1).to_i - 1].to_s }
    end
    ActiveSupport::Notifications.subscribed(suscriptor, 'sql.active_record') { yield }
    sqls
  end

  def tabla(sql)
    sql[/FROM "(\w+)"/, 1]
  end

  # Facturas enviadas en orden DESCENDENTE por id (el peor caso para quien no ordena).
  def cobro_en_orden_inverso
    facturas = @facturas.sort_by(&:id).reverse
    RecibosIngreso.create_update_recibo(payload_recibo(facturas.map { |f| detalle(f, 10) }), true)
  end

  test 'B12 el cobro bloquea al cliente ANTES que las facturas y la factura antes que la secuencia' do
    res = nil
    sqls = locks_emitidos { res = cobro_en_orden_inverso }
    assert res.status_valid, res.get_msgs.inspect
    tablas = sqls.map { |s| tabla(s) }
    primero = ->(t) { tablas.index(t) }
    assert primero.call('clientes'), "sin lock de cliente: #{tablas.inspect}"
    assert primero.call('cabecera_facturas'), "sin lock de facturas: #{tablas.inspect}"
    assert primero.call('secuencia_facturas'), "sin lock de secuencia: #{tablas.inspect}"
    assert_operator primero.call('clientes'), :<, primero.call('cabecera_facturas'), "el cliente debe bloquearse primero: #{tablas.inspect}"
    assert_operator primero.call('cabecera_facturas'), :<, primero.call('secuencia_facturas'), "la secuencia debe bloquearse al final: #{tablas.inspect}"
  end

  test 'B13/B14 el lock de facturas es ORDER BY id ASC con los ids ascendentes aunque lleguen invertidos' do
    sqls = locks_emitidos { cobro_en_orden_inverso }
    lock_facturas = sqls.find { |s| tabla(s) == 'cabecera_facturas' && s =~ /IN \(([\d, ]+)\)/ && Regexp.last_match(1).split(',').size == 3 }
    assert lock_facturas, "no se emitio el lock de las 3 facturas: #{sqls.inspect}"
    ids = lock_facturas[/IN \(([\d, ]+)\)/, 1].split(',').map { |i| Integer(i.strip) }
    assert_equal @facturas.map(&:id).sort, ids, 'los ids del lock deben ir ascendentes'
    assert_match(/ORDER BY "cabecera_facturas"\."id" ASC FOR UPDATE/, lock_facturas, 'el lock de facturas debe ordenar por id ascendente')
    lock_clientes = sqls.find { |s| tabla(s) == 'clientes' }
    assert_match(/ORDER BY "clientes"\."id" ASC FOR UPDATE/, lock_clientes, 'el lock de clientes debe ordenar por id ascendente')
  end

  # Se consulta desde OTRA conexion fuera de transaccion: pg_stat_activity se congela por transaccion y la nuestra esta abierta.
  def cobro_espera_cliente?
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |c|
        c.select_value("SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock' AND query LIKE '%FOR UPDATE%' AND query LIKE '%\"clientes\"%'").to_i.positive?
      end
    end.value
  end

  # Segunda conexion real: retiene el lock del cliente; el cobro debe quedar esperando EN el cliente sin haber tomado ninguna factura.
  # Sin lock de cliente (o con las facturas antes), el cobro ya tendria las facturas bloqueadas (NOWAIT falla) o no esperaria.
  test 'B12 con el cliente retenido por otra conexion el cobro espera en el cliente y no ha bloqueado ninguna factura' do
    payload = payload_recibo(@facturas.sort_by(&:id).reverse.map { |f| detalle(f, 10) })
    hilo = nil
    esperando = nil
    facturas_libres = nil
    ActiveRecord::Base.transaction do
      Cliente.where(id: @cliente.id).lock.pluck(:id)
      hilo = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:current_user] = { id: @user.id }
          RecibosIngreso.create_update_recibo(payload, true)
        end
      end
      limite = Time.now + 10
      until esperando || Time.now > limite
        esperando = cobro_espera_cliente?
        sleep 0.05 unless esperando
      end
      facturas_libres = begin
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.execute("SET LOCAL lock_timeout = '200ms'")
          CabeceraFactura.where(id: @facturas.map(&:id)).lock.pluck(:id).size == @facturas.size
        end
      rescue ActiveRecord::LockWaitTimeout, ActiveRecord::StatementInvalid
        false
      end
    end
    res = hilo.value
    assert esperando, 'el cobro debio quedar esperando el lock del cliente'
    assert facturas_libres, 'mientras espera al cliente el cobro NO debe tener bloqueada ninguna factura (orden cliente -> facturas)'
    assert res.status_valid, res.get_msgs.inspect
  end
end
