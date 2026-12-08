require 'test_helper'
require_relative '../support/cobros_helper'

# Autenticacion/autorizacion del cobro por el endpoint real y configuracion de mora por HTTP. Sin fixtures.
class RecibosIngresosCobroControllerTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 5_000.0, balances_facturas: [5_000.0])
    @cliente.update_columns(estado: true)
    @headers = @user.create_new_auth_token.merge('X-Empresa-Id' => EMPRESA_PRUEBA)
    @permiso_ids = []
  end

  teardown do
    ActiveRecord::Base.connection.execute("DELETE FROM users_roles WHERE user_id = #{@user.id}") if @user
    if @role
      RolPermisoAccion.where(role_id: @role.id).delete_all
      Role.where(id: @role.id).delete_all
    end
    PermisoAccion.where(id: @permiso_accion_ids).delete_all
    Permiso.where(id: @permiso_ids).delete_all
    Accion.where(id: @accion_ids).delete_all
    limpiar_cobros
  end

  def conceder(permiso_descripcion, *acciones)
    permiso = Permiso.new(nombre: permiso_descripcion, descripcion: permiso_descripcion)
    permiso.save!(validate: false)
    @permiso_ids = [permiso.id]
    @role = Role.new(nombre: 'rol-prueba', descripcion: 'x', estado: true)
    @role.save!(validate: false)
    acciones.each do |descripcion|
      accion = Accion.new(nombre: descripcion, descripcion: descripcion)
      accion.save!(validate: false)
      permiso_accion = PermisoAccion.new(permiso_id: permiso.id, accion_id: accion.id)
      permiso_accion.save!(validate: false)
      (@accion_ids ||= []) << accion.id
      (@permiso_accion_ids ||= []) << permiso_accion.id
      RolPermisoAccion.new(role_id: @role.id, permiso_accion_id: permiso_accion.id).save!(validate: false)
    end
    ActiveRecord::Base.connection.execute("INSERT INTO users_roles (user_id, role_id) VALUES (#{@user.id}, #{@role.id})")
  end

  def cuerpo
    payload_recibo([{ cabecera_factura_id: @facturas[0].id, deposito: 1000, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true,
                      modo_mora: 'personalizada', mora_aplicable: 0, balance_esperado: 5000.0 }])
  end

  def cobrar(headers = @headers)
    post '/recibos_ingresos', params: cuerpo.to_json, headers: headers.merge('Content-Type' => 'application/json')
  end

  def recibos
    RecibosIngreso.where(cliente_id: @cliente.id).count
  end

  test 'sin autenticacion no se registra el recibo' do
    cobrar({})
    assert_response :unauthorized
    assert_equal 0, recibos
  end

  test 'usuario autenticado sin permiso de recibos: 403 y no se registra nada' do
    cobrar
    assert_response :forbidden
    assert_equal 0, recibos
    assert_equal 5000.0, @facturas[0].reload.balance
  end

  test 'solo read_one, read_all, update o destroy: POST no cobra (el permiso de la accion create es el que cuenta)' do
    conceder('recibo_ingreso', 'read_one', 'read_all', 'update', 'destroy', 'get_filtrados', 'revertir_recibo')
    cobrar
    assert_response :forbidden
    assert_equal 0, recibos
    assert_equal 5000.0, @facturas[0].reload.balance
  end

  test 'solo read_one: 403' do
    conceder('recibo_ingreso', 'read_one')
    cobrar
    assert_response :forbidden
    assert_equal 0, recibos
  end

  test 'permiso de otro modulo con accion create no autoriza recibos' do
    conceder('cliente', 'create')
    cobrar
    assert_response :forbidden
    assert_equal 0, recibos
  end

  test 'solo create: PUT es 403 (exige recibo_ingreso_update)' do
    conceder('recibo_ingreso', 'create')
    put '/recibos_ingresos/1', params: cuerpo.to_json, headers: @headers.merge('Content-Type' => 'application/json')
    assert_response :forbidden
    assert_equal 0, recibos
  end

  test 'usuario con permiso recibo_ingreso_create: el cobro con mora personalizada legitima se registra' do
    conceder('recibo_ingreso', 'create')
    cobrar
    assert_response :success, response.body
    assert_equal 1, recibos
    assert_equal 4000.0, @facturas[0].reload.balance
  end

  test 'solo update: PUT pasa la autorizacion (404 por id inexistente, no 403), POST sigue en 403' do
    conceder('recibo_ingreso', 'update')
    cobrar
    assert_response :forbidden
    put '/recibos_ingresos/1', params: cuerpo.to_json, headers: @headers.merge('Content-Type' => 'application/json')
    assert_response :not_found
    assert_equal 0, recibos
  end

  test 'sin FIREBASE_EMPRESA_ID: 503 empresa_no_configurada en cobro y reporte, sin escribir' do
    conceder('recibo_ingreso', 'create')
    ENV.delete('FIREBASE_EMPRESA_ID')
    cobrar
    assert_response :service_unavailable
    assert_equal 'empresa_no_configurada', JSON.parse(response.body).dig('data', 'codigo')
    assert_equal 0, recibos
    get '/reportes/custom/cuentas_cobrar', params: { tipo_reporte: 'cuentas_cobrar', tipo: Report::CxC.por_cliente, cliente_id: @cliente.id, include_mora: 'true', desde: '2026-12-01', hasta: '2026-12-01' }, headers: @headers
    assert_response :service_unavailable
    assert_equal 'empresa_no_configurada', JSON.parse(response.body).dig('data', 'codigo')
  end

  test 'cabecera de otra empresa: se rechaza y no elige configuracion' do
    conceder('recibo_ingreso', 'create')
    post '/recibos_ingresos', params: cuerpo.to_json, headers: @headers.merge('Content-Type' => 'application/json', 'X-Empresa-Id' => 'otra-empresa')
    assert_response :service_unavailable
    assert_equal 0, recibos
  end

  test 'configuracion de mora no disponible por HTTP: 503 con codigo estable y sin escribir' do
    conceder('recibo_ingreso', 'create')
    configurar_mora(-> { raise 'Firebase caido' })
    cobrar
    assert_response :service_unavailable
    assert_equal 'configuracion_mora_no_disponible', JSON.parse(response.body).dig('data', 'codigo')
    assert_equal 0, recibos
  end

  test 'config deshabilitada por HTTP con mora > 0: 409 mora_deshabilitada' do
    conceder('recibo_ingreso', 'create')
    configurar_mora(false)
    cuerpo_manipulado = cuerpo.merge(usa_mora: false, mora: 10, total: 1010, bruto: 1000)
    cuerpo_manipulado[:detalle_recibos][0][:mora] = 10
    cuerpo_manipulado[:metodos_de_pago] = [{ forma_pago: 'Efectivo', monto: 1010 }]
    post '/recibos_ingresos', params: cuerpo_manipulado.to_json, headers: @headers.merge('Content-Type' => 'application/json')
    assert_response :conflict
    assert_equal 'mora_deshabilitada', JSON.parse(response.body).dig('data', 'codigo')
    assert_equal 0, recibos
  end

  test 'reporte con include_mora y configuracion deshabilitada: 409; no disponible: 503' do
    params = { tipo_reporte: 'cuentas_cobrar', tipo: Report::CxC.por_cliente, cliente_id: @cliente.id, include_mora: 'true', desde: '2026-12-01', hasta: '2026-12-01' }
    configurar_mora(false)
    get '/reportes/custom/cuentas_cobrar', params: params, headers: @headers
    assert_response :conflict
    assert_equal 'mora_deshabilitada', JSON.parse(response.body).dig('data', 'codigo')
    configurar_mora(-> { raise 'caido' })
    get '/reportes/custom/cuentas_cobrar', params: params, headers: @headers
    assert_response :service_unavailable
    configurar_mora(true)
    get '/reportes/custom/cuentas_cobrar', params: params, headers: @headers
    assert_response :success
  end
  # --- anulacion (revertir) y borrado: autorizacion y efecto financiero ---------------------------------------------------

  def recibo_cobrado
    res = RecibosIngreso.create_update_recibo(cuerpo, true)
    assert res.status_valid, res.get_msgs.inspect
    RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last
  end

  def revertir(recibo, headers = @headers)
    get "/recibos_ingresos/revertir/by_id/#{recibo.id}", headers: headers
  end

  test 'revertir sin sesion: 401; sin permiso: 403; con solo create: 403; nada cambia' do
    recibo = recibo_cobrado
    antes = [@facturas[0].reload.balance, @cliente.reload.balance]
    revertir(recibo, {})
    assert_response :unauthorized
    revertir(recibo)
    assert_response :forbidden
    conceder('recibo_ingreso', 'create', 'destroy', 'read_all')
    revertir(recibo)
    assert_response :forbidden
    assert RecibosIngreso.exists?(recibo.id)
    assert_equal antes, [@facturas[0].reload.balance, @cliente.reload.balance]
  end

  test 'revertir con recibo_ingreso_revertir_recibo: anula y restaura los balances' do
    recibo = recibo_cobrado
    assert_equal 4000.0, @facturas[0].reload.balance
    conceder('recibo_ingreso', 'revertir_recibo')
    revertir(recibo)
    assert_response :success, response.body
    assert_equal [5000.0, 5000.0], [@facturas[0].reload.balance, @cliente.reload.balance]
    refute RecibosIngreso.exists?(recibo.id)
  end

  test 'DELETE sin sesion 401, sin permiso 403; con destroy y efecto financiero: 409 sin borrar ni tocar balances' do
    recibo = recibo_cobrado
    delete "/recibos_ingresos/#{recibo.id}", headers: {}
    assert_response :unauthorized
    delete "/recibos_ingresos/#{recibo.id}", headers: @headers
    assert_response :forbidden
    conceder('recibo_ingreso', 'destroy')
    delete "/recibos_ingresos/#{recibo.id}", headers: @headers
    assert_response :conflict
    assert_match(/anúlelo/, JSON.parse(response.body)['msg'].join(' '))
    assert RecibosIngreso.exists?(recibo.id)
    assert_equal [4000.0, 4000.0], [@facturas[0].reload.balance, @cliente.reload.balance]
    assert_equal 1, DetalleRecibo.where(recibos_ingreso_id: recibo.id).count
  end

  test 'DELETE de un recibo sin detalles (sin efecto financiero) con permiso destroy se permite' do
    vacio = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, total: 0, fecha_equivalente: Time.zone.now, estado: true)
    vacio.save!(validate: false)
    conceder('recibo_ingreso', 'destroy')
    delete "/recibos_ingresos/#{vacio.id}", headers: @headers
    assert_response :success, response.body
  end
end
