require 'test_helper'
require_relative '../support/cobros_helper'

# Politica de acceso vigente (decision confirmada): los usuarios autenticados leen recibos, clientes, balances y CxC sin permisos
# adicionales; sin autenticacion no se lee nada; crear/actualizar/eliminar/anular recibos exigen su permiso por accion; la mora
# personalizada la usa quien puede cobrar (sin permiso extra). Ver docs/seguridad-cobros.md. Sin fixtures; transacciones reales.
class PermisosRecibosTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 5_000.0, balances_facturas: [5_000.0])
    @cliente.update_columns(estado: true)
    @facturas[0].update_columns(fecha_equivalente: Time.zone.local(2026, 12, 1, 10), numero_comprobante: 'E32PERM1', condicion: 'Credito')
    # El serializador de facturas exige tipo_factura.descripcion (dato real siempre presente en una instalacion).
    @descripcion_previa = @tipo_factura.descripcion
    @tipo_factura.update_columns(descripcion: 'Factura de prueba') if @descripcion_previa.nil?
    @json = { 'Content-Type' => 'application/json', 'X-Empresa-Id' => EMPRESA_PRUEBA }
    @headers = @user.create_new_auth_token.merge(@json)
    @permiso_ids = []
    @accion_ids = []
    @pa_ids = []
  end

  teardown do
    TipoFactura.where(id: @tipo_factura.id).update_all(descripcion: nil) if @descripcion_previa.nil?
    ActiveRecord::Base.connection.execute("DELETE FROM users_roles WHERE user_id = #{@user.id}")
    if @role
      RolPermisoAccion.where(role_id: @role.id).delete_all
      Role.where(id: @role.id).delete_all
    end
    PermisoAccion.where(id: @pa_ids).delete_all
    Permiso.where(id: @permiso_ids).delete_all
    Accion.where(id: @accion_ids).delete_all
    limpiar_cobros
  end

  # Acumula acciones sobre un unico permiso `recibo_ingreso` y un unico rol del usuario.
  def conceder(*acciones)
    unless @role
      @permiso = Permiso.new(nombre: 'recibo_ingreso', descripcion: 'recibo_ingreso')
      @permiso.save!(validate: false)
      @permiso_ids << @permiso.id
      @role = Role.new(nombre: 'rol-perm', descripcion: 'x', estado: true)
      @role.save!(validate: false)
      ActiveRecord::Base.connection.execute("INSERT INTO users_roles (user_id, role_id) VALUES (#{@user.id}, #{@role.id})")
    end
    acciones.each do |nombre|
      accion = Accion.find_by(nombre: nombre)
      unless accion
        accion = Accion.new(nombre: nombre, descripcion: nombre)
        accion.save!(validate: false)
        @accion_ids << accion.id
      end
      pa = PermisoAccion.new(permiso_id: @permiso.id, accion_id: accion.id)
      pa.save!(validate: false)
      @pa_ids << pa.id
      RolPermisoAccion.new(role_id: @role.id, permiso_accion_id: pa.id).save!(validate: false)
    end
  end

  def quitar_roles
    ActiveRecord::Base.connection.execute("DELETE FROM users_roles WHERE user_id = #{@user.id}")
  end

  def detalle(deposito, mora = 0, modo = 'personalizada')
    { cabecera_factura_id: @facturas[0].id, deposito: deposito, mora: mora, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true,
      modo_mora: modo, mora_aplicable: mora, balance_esperado: @facturas[0].reload.balance }
  end

  def cobrar(deposito = 100, mora = 0, headers = @headers)
    post '/recibos_ingresos', params: payload_recibo([detalle(deposito, mora)]).to_json, headers: headers
  end

  def recibo_existente
    conceder('create')
    cobrar
    assert_response :success, response.body
    RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last
  end

  def balances
    [@facturas[0].reload.balance, @cliente.reload.balance, RecibosIngreso.where(cliente_id: @cliente.id).count]
  end

  LECTURAS = lambda do |c, r|
    [["/recibos_ingresos/#{r.id}", [200]], ['/recibos_ingresos', [200]], ['/recibos_ingresos/filtro/E32PERM1', [200]], ["/clientes/#{c.id}", [200]],
     ["/clientes/custom/get_balances/#{c.id}", [200]],
     ["/reportes/custom/cuentas_cobrar?tipo_reporte=cuentas_cobrar&tipo=#{Report::CxC.por_cliente}&cliente_id=#{c.id}&include_mora=true&desde=2026-12-01&hasta=2026-12-01", [200]]]
  end

  # --- Lecturas: autenticado sin roles, si; anonimo, no ---------------------------------------------------------------------------

  test 'usuario autenticado SIN roles lee recibos, clientes, balances y CxC (decision confirmada)' do
    conceder('create')
    cobrar
    quitar_roles
    recibo = RecibosIngreso.where(cliente_id: @cliente.id).last
    LECTURAS.call(@cliente, recibo).each do |ruta, validos|
      get ruta, headers: @headers
      assert_includes validos, response.status, "#{ruta} => #{response.status} #{response.body[0, 120]}"
    end
  end

  test 'sin autenticacion: 401 en todas las lecturas' do
    recibo = recibo_existente
    LECTURAS.call(@cliente, recibo).each do |ruta, _|
      get ruta, headers: @json
      assert_equal 401, response.status, ruta
    end
  end

  test 'en produccion y cualquier entorno distinto de development la autenticacion se exige (el bypass es solo de development)' do
    fuente = File.read(Rails.root.join('app/controllers/application_controller.rb'))
    condicion = fuente[/^\s*if (ENV\["RAILS_ENV"\][^\n]+)$/, 1]
    assert condicion, 'no se encontro la condicion que activa validateUserIsLogging!'
    evaluar = ->(entorno) { eval(condicion.sub('ENV', "{ 'RAILS_ENV' => #{entorno.inspect} }")) } # rubocop:disable Security/Eval
    assert evaluar.call('production')
    assert evaluar.call('test')
    assert evaluar.call('staging')
    assert evaluar.call(nil)
    refute evaluar.call('development')
    assert_includes ApplicationController._process_action_callbacks.map(&:filter), :validateUserIsLogging!
  end

  # --- Escrituras: permiso por accion ------------------------------------------------------------------------------------------

  test 'sin ningun permiso: crear, actualizar, eliminar y anular son 403 y no cambian nada' do
    recibo = recibo_existente
    quitar_roles
    antes = balances
    cobrar
    assert_response :forbidden
    put "/recibos_ingresos/#{recibo.id}", params: payload_recibo([detalle(10)]).to_json, headers: @headers
    assert_response :forbidden
    delete "/recibos_ingresos/#{recibo.id}", headers: @headers
    assert_response :forbidden
    get "/recibos_ingresos/revertir/by_id/#{recibo.id}", headers: @headers
    assert_response :forbidden
    assert_equal antes, balances
    assert RecibosIngreso.exists?(recibo.id)
  end

  # El 403 usa el formato estandar { data: nil, msg: [..] } (lista: el interceptor del FE solo notifica listas) con un mensaje por accion.
  # Un msg string producia un 403 silencioso en la pantalla. El permiso exigido por accion no cambia (ver pruebas anteriores).
  test '403 por accion: formato estandar (msg lista, data nil) con mensaje propio y sin escrituras' do
    recibo = recibo_existente
    quitar_roles
    antes = balances
    esperado = {
      'crear' => 'No tienes permiso para registrar recibos.',
      'modificar' => 'No tienes permiso para modificar recibos.',
      'eliminar' => 'No tienes permiso para eliminar recibos.',
      'anular' => 'No tienes permiso para anular recibos.'
    }
    obtenido = {}
    cobrar
    obtenido['crear'] = JSON.parse(response.body)
    put "/recibos_ingresos/#{recibo.id}", params: payload_recibo([detalle(10)]).to_json, headers: @headers
    obtenido['modificar'] = JSON.parse(response.body)
    delete "/recibos_ingresos/#{recibo.id}", headers: @headers
    obtenido['eliminar'] = JSON.parse(response.body)
    get "/recibos_ingresos/revertir/by_id/#{recibo.id}", headers: @headers
    obtenido['anular'] = JSON.parse(response.body)
    esperado.each do |accion, mensaje|
      cuerpo = obtenido.fetch(accion)
      assert_kind_of Array, cuerpo['msg'], "#{accion}: msg debe ser una lista"
      assert_equal [mensaje], cuerpo['msg'], accion
      assert cuerpo.key?('data') && cuerpo['data'].nil?, "#{accion}: data debe ser null"
    end
    assert_equal antes, balances
    assert RecibosIngreso.exists?(recibo.id)
  end

  test 'anular sin revertir_recibo no menciona registrar y la peticion directa sigue siendo 403' do
    recibo = recibo_existente # solo create
    get "/recibos_ingresos/revertir/by_id/#{recibo.id}", headers: @headers
    assert_response :forbidden
    assert_equal ['No tienes permiso para anular recibos.'], JSON.parse(response.body)['msg']
    refute_match(/registrar/, response.body)
  end

  test 'solo create: cobra (200) pero PUT, DELETE y anular siguen siendo 403' do
    recibo = recibo_existente
    antes = balances
    put "/recibos_ingresos/#{recibo.id}", params: payload_recibo([detalle(10)]).to_json, headers: @headers
    assert_response :forbidden
    delete "/recibos_ingresos/#{recibo.id}", headers: @headers
    assert_response :forbidden
    get "/recibos_ingresos/revertir/by_id/#{recibo.id}", headers: @headers
    assert_response :forbidden
    assert_equal antes, balances
  end

  test 'mora personalizada con solo recibo_ingreso_create: 200, sin permiso adicional' do
    conceder('create')
    @facturas[0].update_columns(fecha_vencimiento: Time.zone.local(2026, 12, 2, 12))
    travel_to(Time.zone.local(2026, 12, 8, 10)) do
      post '/recibos_ingresos', params: payload_recibo([detalle(500, 100)], fecha_calculo: '2026-12-08').to_json, headers: @headers
    end
    assert_response :success, response.body
    assert_equal 100.0, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).last.mora
    assert_equal 4_500.0, @facturas[0].reload.balance
  end

  test 'sin revertir_recibo no se anula; con revertir_recibo si, y restaura balances' do
    recibo = recibo_existente # solo create
    get "/recibos_ingresos/revertir/by_id/#{recibo.id}", headers: @headers
    assert_response :forbidden
    assert_equal 4_900.0, @facturas[0].reload.balance
    conceder('revertir_recibo')
    get "/recibos_ingresos/revertir/by_id/#{recibo.id}", headers: @headers
    assert_response :success, response.body
    assert_equal [5_000.0, 5_000.0], [@facturas[0].reload.balance, @cliente.reload.balance]
  end

  test 'sin destroy no se elimina; con destroy un recibo con efecto financiero responde 409 y no se borra' do
    recibo = recibo_existente # solo create
    delete "/recibos_ingresos/#{recibo.id}", headers: @headers
    assert_response :forbidden
    assert RecibosIngreso.exists?(recibo.id)
    conceder('destroy')
    delete "/recibos_ingresos/#{recibo.id}", headers: @headers
    assert_response :conflict
    assert RecibosIngreso.exists?(recibo.id)
    assert_equal 4_900.0, @facturas[0].reload.balance
  end

  test 'con permiso update: PUT pasa la autorizacion pero el servidor no permite editar un recibo existente (409) y no cambia nada' do
    recibo = recibo_existente # create
    conceder('update')
    antes = balances
    put "/recibos_ingresos/#{recibo.id}", params: payload_recibo([detalle(10)]).to_json, headers: @headers
    assert_response :conflict
    assert_equal 'cobro_invalido', JSON.parse(response.body).dig('data', 'codigo')
    assert_match(/anule el recibo/, response.body)
    assert_equal antes, balances
  end

  test 'con permiso update pero sin create: POST sigue siendo 403 (cada accion exige su permiso)' do
    conceder('update')
    antes = balances
    cobrar
    assert_response :forbidden
    assert_equal antes, balances
  end
end
