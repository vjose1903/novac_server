require 'test_helper'
require_relative '../support/cobros_helper'

# Configuracion de mora (usa_mora en Firebase) validada por el servidor. El proveedor es un doble inyectable: nunca se
# usan credenciales ni red reales. Transacciones reales, sin fixtures.
class MoraConfiguracionTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 100_000.0, balances_facturas: [49_350.0])
    @facturas[0].update_columns(fecha_vencimiento: Time.zone.local(2026, 12, 2, 12))
    previo = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, total: 121_400, fecha_equivalente: Time.zone.local(2026, 11, 19, 10), estado: true)
    previo.save!(validate: false)
    DetalleRecibo.new(recibos_ingreso_id: previo.id, cabecera_factura_id: @facturas[0].id, deposito: 121_400.0, mora: 0.0, balance_anterior_factura: 170_750.0, balance_factura: 49_350.0, is_ultimo: true).save!(validate: false)
  end
  teardown { limpiar_cobros }

  def detalle(deposito, mora, extra = {})
    { cabecera_factura_id: @facturas[0].id, deposito: deposito, mora: mora, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true,
      modo_mora: 'automatica', porcentaje_mora: 2, mora_aplicable: mora, balance_esperado: @facturas[0].reload.balance }.merge(extra)
  end

  def cobrar(payload)
    travel_to(Time.zone.local(2026, 12, 8, 10)) { RecibosIngreso.create_update_recibo(payload, true) }
  end

  def estado
    [@facturas[0].reload.balance, @cliente.reload.balance, RecibosIngreso.where(cliente_id: @cliente.id).count, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).count]
  end

  def con_mora(extra = {})
    payload_recibo([detalle(1000, 191.03)], fecha_calculo: '2026-12-08').merge(extra)
  end

  def sin_mora(extra = {})
    payload_recibo([detalle(1000, 0, porcentaje_mora: 0)], fecha_calculo: '2026-12-08').merge(extra)
  end

  def assert_codigo(res, codigo, status)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[status], res.get_status, res.get_msgs.inspect
    assert_equal codigo, res.get_data[:codigo]
  end

  test 'habilitada: el flujo actual registra el cobro con mora' do
    antes = estado
    res = cobrar(con_mora)
    assert res.status_valid, res.get_msgs.inspect
    refute_equal antes, estado
    assert_equal 191.03, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).order(:id).last.mora
  end

  test 'deshabilitada: un cobro sin mora (porcentaje 0) se registra' do
    configurar_mora(false)
    res = cobrar(sin_mora(usa_mora: false))
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 0.0, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).order(:id).last.mora
  end

  test 'solicitud manipulada: mora > 0 con la configuracion deshabilitada se rechaza sin escribir' do
    configurar_mora(false)
    antes = estado
    assert_codigo cobrar(con_mora(usa_mora: false)), 'mora_deshabilitada', :conflict
    assert_equal antes, estado
    # mora personalizada, mora de cabecera y porcentaje > 0 tambien
    assert_codigo cobrar(payload_recibo([detalle(1000, 50, modo_mora: 'personalizada')], fecha_calculo: '2026-12-08').merge(usa_mora: false)), 'mora_deshabilitada', :conflict
    assert_codigo cobrar(sin_mora(usa_mora: false, mora: 5)), 'mora_deshabilitada', :conflict
    assert_codigo cobrar(payload_recibo([detalle(1000, 0, porcentaje_mora: 2)], fecha_calculo: '2026-12-08').merge(usa_mora: false)), 'mora_deshabilitada', :conflict
    assert_equal antes, estado
  end

  test 'config desactualizada: el cliente cree habilitada y el servidor deshabilitada (y al reves) => configuracion_mora_cambio' do
    antes = estado
    configurar_mora(false)
    res = cobrar(con_mora(usa_mora: true))
    assert_codigo res, 'configuracion_mora_cambio', :conflict
    assert_equal false, res.get_data[:usa_mora_servidor]
    configurar_mora(true)
    res = cobrar(sin_mora(usa_mora: false))
    assert_codigo res, 'configuracion_mora_cambio', :conflict
    assert_equal true, res.get_data[:usa_mora_servidor]
    assert_equal antes, estado
  end

  test 'sin usa_mora en el cuerpo: contrato desactualizado' do
    payload = con_mora
    payload.delete(:usa_mora)
    assert_codigo cobrar(payload), 'contrato_desactualizado', :conflict
    assert_codigo cobrar(con_mora(usa_mora: 'true')), 'contrato_desactualizado', :conflict
  end

  test 'proveedor nil, valor de otro tipo o Firebase caido: 503 configuracion_mora_no_disponible sin escribir' do
    antes = estado
    [nil, 'true', 1, -> { raise 'Firestore respondio 503' }, -> { raise Timeout::Error }].each do |valor|
      configurar_mora(valor)
      assert_codigo cobrar(con_mora), 'configuracion_mora_no_disponible', :service_unavailable
      assert_codigo cobrar(sin_mora), 'configuracion_mora_no_disponible', :service_unavailable
    end
    assert_equal antes, estado
  end

  test 'tras el TTL negativo, al recuperarse el proveedor el cobro procede' do
    configurar_mora(-> { raise 'caido' })
    assert_codigo cobrar(con_mora), 'configuracion_mora_no_disponible', :service_unavailable
    configurar_mora(true)
    assert cobrar(con_mora).status_valid
  end

  test 'empresa: sin FIREBASE_EMPRESA_ID => 503 empresa_no_configurada, no se llama al proveedor y no se escribe' do
    llamadas = 0
    configurar_mora(-> { llamadas += 1; true })
    ENV.delete('FIREBASE_EMPRESA_ID')
    antes = estado
    # Aunque el cliente declare una empresa valida, no se confia en ella.
    [EMPRESA_PRUEBA, nil, ''].each do |empresa|
      assert_codigo cobrar(con_mora(empresa_id: empresa)), 'empresa_no_configurada', :service_unavailable
    end
    ENV['FIREBASE_EMPRESA_ID'] = '../x'
    assert_codigo cobrar(con_mora), 'empresa_no_configurada', :service_unavailable
    assert_equal 0, llamadas
    assert_equal antes, estado
  end

  test 'empresa: la del cliente solo se verifica; una distinta se rechaza y nunca elige la configuracion' do
    consultadas = []
    configurar_mora(->(*) { true })
    MoraConfiguracion.proveedor = ->(empresa) { consultadas << empresa; true }
    antes = estado
    [con_mora(empresa_id: 'empresa-de-otro'), con_mora(empresa_id: 'x' * 200)].each do |payload|
      assert_codigo cobrar(payload), 'configuracion_mora_no_disponible', :service_unavailable
    end
    assert_empty consultadas
    assert_equal antes, estado
    assert cobrar(con_mora(empresa_id: nil)).status_valid
    assert_equal [EMPRESA_PRUEBA], consultadas
  end

  test 'aislamiento por empresa: la cache se separa por empresa' do
    MoraConfiguracion.reiniciar!
    MoraConfiguracion.proveedor = ->(empresa) { empresa == 'empresa-a' }
    ENV['FIREBASE_EMPRESA_ID'] = 'empresa-a'
    assert_equal true, MoraConfiguracion.habilitada?('')
    ENV['FIREBASE_EMPRESA_ID'] = 'empresa-b'
    assert_equal false, MoraConfiguracion.habilitada?('')
    ENV['FIREBASE_EMPRESA_ID'] = 'empresa-a'
    assert_equal true, MoraConfiguracion.habilitada?('')
  end

  test 'cache negativa: un fallo no se repite inmediatamente, se reintenta tras el TTL negativo y nunca es true/false' do
    llamadas = 0
    ahora = 100.0
    MoraConfiguracion.reiniciar!
    ENV['FIREBASE_EMPRESA_ID'] = EMPRESA_PRUEBA
    MoraConfiguracion.reloj = -> { ahora }
    falla = true
    MoraConfiguracion.proveedor = ->(_e) { llamadas += 1; raise 'caido' if falla; true }
    2.times { assert_raises(MoraConfiguracion::NoDisponible) { MoraConfiguracion.habilitada?('') } }
    assert_equal 1, llamadas
    ahora += MoraConfiguracion::TTL_NEGATIVO + 1
    falla = false
    assert_equal true, MoraConfiguracion.habilitada?('')
    assert_equal 2, llamadas
    # Valor invalido (nil) tambien se cachea como fallo, no como false.
    MoraConfiguracion.invalidar
    MoraConfiguracion.proveedor = ->(_e) { llamadas += 1; nil }
    2.times { assert_raises(MoraConfiguracion::NoDisponible) { MoraConfiguracion.habilitada?('') } }
    assert_equal 3, llamadas
  end

  test 'cache: TTL corto, invalidacion explicita y sin lecturas repetidas' do
    llamadas = 0
    ahora = 100.0
    MoraConfiguracion.reiniciar!
    ENV['FIREBASE_EMPRESA_ID'] = 'e1'
    MoraConfiguracion.reloj = -> { ahora }
    MoraConfiguracion.proveedor = ->(_e) { llamadas += 1; llamadas < 2 }
    assert_equal true, MoraConfiguracion.habilitada?('')
    assert_equal true, MoraConfiguracion.habilitada?('')
    assert_equal 1, llamadas
    ahora += MoraConfiguracion::TTL + 1
    assert_equal false, MoraConfiguracion.habilitada?('')
    MoraConfiguracion.proveedor = ->(_e) { llamadas += 1; true }
    assert_equal false, MoraConfiguracion.habilitada?('')
    MoraConfiguracion.invalidar('e1')
    assert_equal true, MoraConfiguracion.habilitada?('')
  end

  test 'la lectura de red ocurre fuera de la transaccion de cobro' do
    transacciones = []
    configurar_mora(-> { transacciones << RecibosIngreso.connection.open_transactions; true })
    assert cobrar(con_mora).status_valid
    assert_equal [0], transacciones
  end

  test 'config cambiada durante el cobro: el cobro en curso usa la lectura previa a la transaccion; el siguiente la ve' do
    # Decision documentada: no se re-verifica bajo lock (el cambio entre lectura y commit dura milisegundos y no altera
    # la validez de un cobro que el usuario ya confirmo con la configuracion vigente al iniciarlo).
    valor = true
    configurar_mora(-> { valor })
    primero = cobrar(con_mora)
    assert primero.status_valid
    valor = false
    MoraConfiguracion.invalidar
    assert_codigo cobrar(con_mora(usa_mora: true)), 'configuracion_mora_cambio', :conflict
  end

  test 'control negativo: si el servidor ignorara la configuracion, el cobro manipulado pasaria (la prueba detecta la regresion)' do
    configurar_mora(false)
    payload = con_mora(usa_mora: false)
    res = cobrar(payload)
    assert_equal 'mora_deshabilitada', res.get_data[:codigo]
    # Con la configuracion habilitada el mismo cuerpo, con mora, si se registra: la diferencia la produce la configuracion.
    configurar_mora(true)
    assert cobrar(con_mora).status_valid
  end
  test 'FirebaseConfigurationService#general_boolean: solo booleanValue explicito; documento vacio, texto o empresa invalida lanzan' do
    servicio = FirebaseConfigurationService.new
    documento = nil
    servicio.define_singleton_method(:read_document) { |_ruta| documento }
    documento = { 'fields' => { 'usa_mora' => { 'booleanValue' => true } } }
    assert_equal true, servicio.general_boolean('emp', 'usa_mora')
    documento = { 'fields' => { 'usa_mora' => { 'booleanValue' => false } } }
    assert_equal false, servicio.general_boolean('emp', 'usa_mora')
    [{}, { 'fields' => {} }, { 'fields' => { 'usa_mora' => { 'stringValue' => 'true' } } }, { 'fields' => { 'usa_mora' => { 'nullValue' => nil } } }].each do |doc|
      documento = doc
      assert_raises(RuntimeError) { servicio.general_boolean('emp', 'usa_mora') }
    end
    assert_raises(ArgumentError) { servicio.general_boolean('../x', 'usa_mora') }
  end
  def cliente_anterior(extra = {})
    detalles = [{ cabecera_factura_id: @facturas[0].id, deposito: 1000, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }]
    { cliente_id: @cliente.id, bruto: 1000.0, mora: 0.0, total: 1000.0, forma_pago: 'Efectivo', tipo_factura_id: 17, estado: true,
      metodos_de_pago: [{ forma_pago: 'Efectivo', monto: 1000.0 }], devuelta: 0, empresa_id: EMPRESA_PRUEBA, detalle_recibos: detalles, balance_cliente: 0 }.merge(extra).with_indifferent_access
  end

  test 'empresa sin mora: un cliente anterior al contrato (sin usa_mora ni campos de mora) registra el cobro sin desplegar en dos pasos' do
    configurar_mora(false)
    res = cobrar(cliente_anterior)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 0.0, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).order(:id).last.mora
    assert_equal 48_350.0, @facturas[0].reload.balance
  end

  test 'empresa sin mora: el cliente anterior sigue validado (mora, depositos mayores al balance, factura ajena) y no escribe' do
    configurar_mora(false)
    antes = estado
    assert_codigo cobrar(cliente_anterior(mora: 5.0, total: 1005.0)), 'mora_deshabilitada', :conflict
    exceso = cliente_anterior
    exceso[:detalle_recibos][0][:deposito] = 60_000
    exceso.merge!(bruto: 60_000.0, total: 60_000.0, metodos_de_pago: [{ forma_pago: 'Efectivo', monto: 60_000.0 }])
    assert_codigo cobrar(exceso), 'cobro_invalido', :conflict
    assert_codigo cobrar(cliente_anterior(total: 1.0)), 'cobro_invalido', :conflict
    assert_equal antes, estado
  end

  test 'empresa con mora: el cliente anterior al contrato sigue rechazado con contrato_desactualizado' do
    configurar_mora(true)
    antes = estado
    assert_codigo cobrar(cliente_anterior), 'contrato_desactualizado', :conflict
    assert_equal antes, estado
  end

  test 'usa_mora presente pero no booleano sigue rechazado como contrato desactualizado' do
    configurar_mora(false)
    assert_codigo cobrar(cliente_anterior(usa_mora: 'false')), 'contrato_desactualizado', :conflict
  end

  test 'general_boolean con si_ausente: documento existente sin la clave devuelve el valor; documento inexistente o valor invalido siguen lanzando' do
    servicio = FirebaseConfigurationService.new
    documento = nil
    servicio.define_singleton_method(:read_document) { |_ruta| documento }
    documento = { 'name' => 'Empresas/emp/general_configuration/app', 'fields' => { 'otra' => { 'booleanValue' => true } } }
    assert_equal false, servicio.general_boolean('emp', 'usa_mora', si_ausente: false)
    documento = { 'name' => 'Empresas/emp/general_configuration/app' }
    assert_equal false, servicio.general_boolean('emp', 'usa_mora', si_ausente: false)
    assert_raises(FirebaseConfigurationService::ConfiguracionNoDefinida) { servicio.general_boolean('emp', 'usa_mora') }
    [{}, { 'name' => 'x', 'fields' => { 'usa_mora' => { 'stringValue' => 'true' } } }, { 'name' => 'x', 'fields' => { 'usa_mora' => { 'nullValue' => nil } } }].each do |doc|
      documento = doc
      assert_raises(FirebaseConfigurationService::ConfiguracionNoDefinida) { servicio.general_boolean('emp', 'usa_mora', si_ausente: false) }
    end
  end

  test 'MoraConfiguracion: empresa que nunca definio usa_mora se trata como sin mora (el proveedor por defecto pasa si_ausente: false)' do
    MoraConfiguracion.reiniciar!
    ENV['FIREBASE_EMPRESA_ID'] = EMPRESA_PRUEBA
    recibido = nil
    servicio = FirebaseConfigurationService.new
    servicio.define_singleton_method(:general_boolean) { |emp, key, si_ausente: :error| recibido = [emp, key, si_ausente]; si_ausente }
    original = FirebaseConfigurationService.method(:new)
    FirebaseConfigurationService.define_singleton_method(:new) { |*| servicio }
    begin
      assert_equal false, MoraConfiguracion.habilitada?(EMPRESA_PRUEBA)
    ensure
      FirebaseConfigurationService.define_singleton_method(:new, original)
    end
    assert_equal [EMPRESA_PRUEBA, 'usa_mora', false], recibido
  end

  test 'cliente anterior: factura ajena, mora solo en detalle y usa_mora no booleano en empresa sin mora se rechazan sin escribir' do
    configurar_mora(false)
    antes = estado
    ajeno = Cliente.where.not(id: @cliente.id).first || begin
      c = Cliente.new(nombre: 'Ajeno', balance: 0); c.save!(validate: false); c
    end
    @facturas[0].update_columns(cliente_id: ajeno.id)
    assert_codigo cobrar(cliente_anterior), 'cobro_invalido', :conflict
    @facturas[0].update_columns(cliente_id: @cliente.id)
    solo_detalle = cliente_anterior
    solo_detalle[:detalle_recibos][0][:mora] = 7
    assert_codigo cobrar(solo_detalle), 'mora_deshabilitada', :conflict
    assert_codigo cobrar(cliente_anterior(usa_mora: 0)), 'contrato_desactualizado', :conflict
    assert_equal antes, estado
  end

  test 'cliente anterior: mora vacia o nula se persiste como 0' do
    configurar_mora(false)
    payload = cliente_anterior(mora: nil)
    payload[:detalle_recibos][0][:mora] = ''
    res = cobrar(payload)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 0.0, RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last.mora
    assert_equal 0.0, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).order(:id).last.mora
  end
end
