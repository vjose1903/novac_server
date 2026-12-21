require 'test_helper'
require_relative '../support/cobros_helper'

# Errores de configuracion de mora (usa_mora en Firebase): el 503 conserva su HTTP y su `codigo`, agrega `motivo` y `reintentable`, y el
# mensaje al usuario nunca incluye variables, causas tecnicas ni "Intente de nuevo" cuando la configuracion es permanente. El detalle va al log.
# FAIL-CLOSED: ninguna de estas situaciones registra el cobro ni se interpreta como true/false. Sin fixtures; transacciones reales.
class ConfiguracionMoraMensajesTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  MSG_EMPRESA   = 'El sistema de cobros no está configurado correctamente. Contacta al administrador.'.freeze
  MSG_INVALIDA  = 'La configuración de mora de la empresa no es válida. Contacta al administrador.'.freeze
  MSG_SERVICIO  = 'No se pudo consultar la configuración de cobros. Intenta nuevamente en unos momentos.'.freeze
  TECNICOS      = /FIREBASE_EMPRESA_ID|usa_mora|Firestore|Timeout|empresa_no_configurada|configuracion_mora|Intente de nuevo|RuntimeError/

  setup do
    crear_base_cobros(balance_cliente: 10_000.0, balances_facturas: [5_000.0])
  end
  teardown { limpiar_cobros }

  def detalle(deposito)
    { cabecera_factura_id: @facturas[0].id, deposito: deposito, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true,
      modo_mora: 'automatica', porcentaje_mora: 0, mora_aplicable: 0, balance_esperado: @facturas[0].reload.balance }
  end

  def cobrar(extra = {})
    RecibosIngreso.create_update_recibo(payload_recibo([detalle(100)]).merge(extra), true)
  end

  def estado
    [@facturas[0].reload.balance, @cliente.reload.balance, RecibosIngreso.where(cliente_id: @cliente.id).count]
  end

  def capturar_log
    io = StringIO.new
    anterior = Rails.logger
    Rails.logger = Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = anterior
  end

  def assert_503(res, codigo:, motivo:, reintentable:, mensaje:)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:service_unavailable], res.get_status
    assert_equal codigo, res.get_data[:codigo]
    assert_equal motivo, res.get_data[:motivo]
    assert_equal reintentable, res.get_data[:reintentable]
    assert_equal [mensaje], res.get_msgs
    refute_match TECNICOS, res.get_msgs.join(' '), 'el mensaje al usuario no debe incluir detalles tecnicos'
  end

  test 'usa_mora ausente o invalido en Firebase: motivo mora_no_definida, no reintentable, sin escrituras' do
    antes = estado
    [nil, 'true', 1, -> { raise FirebaseConfigurationService::ConfiguracionNoDefinida, 'La configuración usa_mora no está definida' }].each do |valor|
      configurar_mora(valor)
      assert_503 cobrar, codigo: 'configuracion_mora_no_disponible', motivo: 'mora_no_definida', reintentable: false, mensaje: MSG_INVALIDA
    end
    assert_equal antes, estado
  end

  test 'Firebase caido, lento o con credenciales invalidas: motivo servicio_no_disponible, reintentable, sin escrituras' do
    antes = estado
    [-> { raise 'Firestore respondió 500: {}' }, -> { raise Timeout::Error }, -> { raise 'invalid_grant: credenciales' }].each do |valor|
      configurar_mora(valor)
      assert_503 cobrar, codigo: 'configuracion_mora_no_disponible', motivo: 'servicio_no_disponible', reintentable: true, mensaje: MSG_SERVICIO
    end
    assert_equal antes, estado
  end

  test 'empresa no configurada en el servidor: codigo empresa_no_configurada, motivo empresa_no_configurada, sin consultar el proveedor' do
    llamadas = 0
    configurar_mora(-> { llamadas += 1; true })
    ENV.delete('FIREBASE_EMPRESA_ID')
    antes = estado
    assert_503 cobrar, codigo: 'empresa_no_configurada', motivo: 'empresa_no_configurada', reintentable: false, mensaje: MSG_EMPRESA
    assert_equal 0, llamadas
    assert_equal antes, estado
  end

  test 'empresa de la solicitud distinta de la de la instalacion: motivo empresa_no_corresponde, mismo mensaje de configuracion' do
    consultadas = 0
    configurar_mora(-> { consultadas += 1; true })
    antes = estado
    assert_503 cobrar(empresa_id: 'otra-empresa'), codigo: 'configuracion_mora_no_disponible', motivo: 'empresa_no_corresponde', reintentable: false, mensaje: MSG_EMPRESA
    assert_equal 0, consultadas
    assert_equal antes, estado
  end

  test 'los detalles tecnicos van solo al log del servidor (nunca a la respuesta)' do
    configurar_mora(-> { raise 'Firestore respondió 500: cuerpo-de-error' })
    res = nil
    log = capturar_log { res = cobrar }
    assert_match(/Firestore respondió 500/, log)
    refute_match(/Firestore|cuerpo-de-error/, res.get_msgs.join(' ') + res.get_data.to_json)

    ENV.delete('FIREBASE_EMPRESA_ID')
    log = capturar_log { res = cobrar }
    assert_match(/FIREBASE_EMPRESA_ID/, log)
    refute_match(/FIREBASE_EMPRESA_ID/, res.get_msgs.join(' ') + res.get_data.to_json)
  end

  test 'contrato sin usa_mora booleano: 409 contrato_desactualizado con mensaje de actualizar y sin nombrar el campo' do
    configurar_mora(true)
    antes = estado
    res = nil
    log = capturar_log { res = cobrar(usa_mora: nil) }
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_equal 'contrato_desactualizado', res.get_data[:codigo]
    assert_equal ['La solicitud usa un contrato de cobro desactualizado. Actualice la aplicación.'], res.get_msgs
    assert_match(/usa_mora/, log)
    assert_equal antes, estado
  end

  test 'usa_mora=false explicito permite cobrar sin mora y usa_mora=true valida normalmente (FAIL-CLOSED solo ante la falta de certeza)' do
    configurar_mora(false)
    res = cobrar(usa_mora: false)
    assert res.status_valid, res.get_msgs.inspect
    configurar_mora(true)
    res = cobrar(usa_mora: true)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 2, RecibosIngreso.where(cliente_id: @cliente.id).count
  end

  test 'lectura lenta: el TTL negativo corre desde que termina la lectura, el reintento inmediato no vuelve a esperar' do
    ahora = 100.0
    llamadas = 0
    MoraConfiguracion.reiniciar!
    ENV['FIREBASE_EMPRESA_ID'] = EMPRESA_PRUEBA
    MoraConfiguracion.reloj = -> { ahora }
    MoraConfiguracion.proveedor = ->(_e) { llamadas += 1; ahora += 6.0; raise Timeout::Error } # lectura de 6 s que vence
    2.times do
      e = assert_raises(MoraConfiguracion::NoDisponible) { MoraConfiguracion.habilitada?('') }
      assert_equal 'servicio_no_disponible', e.motivo
    end
    assert_equal 1, llamadas, 'el segundo intento (dentro del TTL negativo) no debe volver a leer'
    ahora += MoraConfiguracion::TTL_NEGATIVO + 1
    assert_raises(MoraConfiguracion::NoDisponible) { MoraConfiguracion.habilitada?('') }
    assert_equal 2, llamadas, 'pasado el TTL negativo se reintenta (no hay cache permanente del fallo)'
  end

  test 'TTL positivo (semantica original): corre desde el inicio de la lectura y vence a los 15 s' do
    ahora = 100.0
    llamadas = 0
    MoraConfiguracion.reiniciar!
    ENV['FIREBASE_EMPRESA_ID'] = EMPRESA_PRUEBA
    MoraConfiguracion.reloj = -> { ahora }
    MoraConfiguracion.proveedor = ->(_e) { llamadas += 1; ahora += 5.0; true }
    assert_equal true, MoraConfiguracion.habilitada?('')
    ahora = 100.0 + MoraConfiguracion::TTL - 1
    MoraConfiguracion.habilitada?('')
    assert_equal 1, llamadas, 'dentro del TTL (desde el inicio de la lectura) sirve la cache'
    ahora = 100.0 + MoraConfiguracion::TTL + 1
    MoraConfiguracion.habilitada?('')
    assert_equal 2, llamadas, 'pasado el TTL contado desde el inicio de la lectura se vuelve a leer (no se amplia la ventana de config obsoleta)'
  end

  test 'cache negativa conserva el motivo: un error permanente repetido dentro de los 4 s sigue siendo mora_no_definida y no reintentable' do
    ahora = 100.0
    llamadas = 0
    MoraConfiguracion.reiniciar!
    ENV['FIREBASE_EMPRESA_ID'] = EMPRESA_PRUEBA
    MoraConfiguracion.reloj = -> { ahora }
    MoraConfiguracion.proveedor = ->(_e) { llamadas += 1; raise FirebaseConfigurationService::ConfiguracionNoDefinida, 'usa_mora no definida' }
    2.times do
      e = assert_raises(MoraConfiguracion::NoDisponible) { MoraConfiguracion.habilitada?('') }
      assert_equal 'mora_no_definida', e.motivo
      refute e.reintentable?
      assert_equal 'La configuración de mora de la empresa no es válida. Contacta al administrador.', e.mensaje_usuario
    end
    assert_equal 1, llamadas, 'la segunda se sirvio desde la cache negativa'
  end

  test 'general_boolean distingue configuracion no definida (permanente) de fallos de lectura (transitorios)' do
    servicio = FirebaseConfigurationService.allocate
    servicio.define_singleton_method(:read_document) { |_p| {} }
    assert_raises(FirebaseConfigurationService::ConfiguracionNoDefinida) { servicio.general_boolean('emp', 'usa_mora') }
    servicio.define_singleton_method(:read_document) { |_p| { 'fields' => { 'usa_mora' => { 'stringValue' => 'true' } } } }
    assert_raises(FirebaseConfigurationService::ConfiguracionNoDefinida) { servicio.general_boolean('emp', 'usa_mora') }
    servicio.define_singleton_method(:read_document) { |_p| raise 'Firestore respondió 500' }
    e = assert_raises(RuntimeError) { servicio.general_boolean('emp', 'usa_mora') }
    refute_kind_of FirebaseConfigurationService::ConfiguracionNoDefinida, e
  end
end
