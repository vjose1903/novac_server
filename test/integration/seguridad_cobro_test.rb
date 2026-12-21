require 'test_helper'
require 'cgi'
require_relative '../support/cobros_helper'

# Auditoria de seguridad del cobro: campos que define el servidor (asignacion masiva), propiedad de las facturas, mensajes de error
# sin detalles internos y la ruta de depuracion sin inyeccion SQL. Sin fixtures; transacciones reales.
class SeguridadCobroTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 5_000.0, balances_facturas: [5_000.0])
    @cliente.update_columns(estado: true)
    @headers = @user.create_new_auth_token.merge('X-Empresa-Id' => EMPRESA_PRUEBA, 'Content-Type' => 'application/json')
    @permiso = Permiso.new(nombre: 'recibo_ingreso', descripcion: 'recibo_ingreso')
    @permiso.save!(validate: false)
    @role = Role.new(nombre: 'rol-seg', descripcion: 'x', estado: true)
    @role.save!(validate: false)
    @accion = Accion.find_by(nombre: 'create') || Accion.new(nombre: 'create', descripcion: 'create').tap { |a| a.save!(validate: false) }
    @pa = PermisoAccion.new(permiso_id: @permiso.id, accion_id: @accion.id)
    @pa.save!(validate: false)
    RolPermisoAccion.new(role_id: @role.id, permiso_accion_id: @pa.id).save!(validate: false)
    ActiveRecord::Base.connection.execute("INSERT INTO users_roles (user_id, role_id) VALUES (#{@user.id}, #{@role.id})")
  end

  teardown do
    ActiveRecord::Base.connection.execute("DELETE FROM users_roles WHERE user_id = #{@user.id}")
    RolPermisoAccion.where(role_id: @role.id).delete_all
    Role.where(id: @role.id).delete_all
    PermisoAccion.where(id: @pa.id).delete_all
    Permiso.where(id: @permiso.id).delete_all
    if @ajena
      CabeceraFactura.where(id: @ajena.id).delete_all
      Cliente.where(id: @otro_cliente.id).delete_all
    end
    limpiar_cobros
  end

  def cuerpo(extra = {}, deposito: 100)
    d = { cabecera_factura_id: @facturas[0].id, deposito: deposito, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }
    payload_recibo([d]).merge(extra)
  end

  def cobrar(extra = {}, **opciones)
    post '/recibos_ingresos', params: cuerpo(extra, **opciones).to_json, headers: @headers
    [response.status, (JSON.parse(response.body) rescue {})]
  end

  def estado
    [@facturas[0].reload.balance, @cliente.reload.balance, RecibosIngreso.where(cliente_id: @cliente.id).count, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).count]
  end

  test 'balance_cliente de la respuesta HTTP es el confirmado por el servidor aunque el cliente envie otro (o ninguno)' do
    [123_456.78, nil].each_with_index do |valor, i|
      estado_http, cuerpo_resp = cobrar({ balance_cliente: valor })
      assert_equal 200, estado_http, response.body
      esperado = 4_900.0 - (i * 100)
      assert_equal esperado, cuerpo_resp.dig('data', 'recibo', 'balance_cliente')
      assert_equal esperado, RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last.balance_cliente
      assert_equal esperado, @cliente.reload.balance
    end
  end

  test 'cobro normal conserva el tipo configurado y el usuario autenticado' do
    estado_http, = cobrar
    assert_equal 200, estado_http, response.body
    recibo = RecibosIngreso.where(cliente_id: @cliente.id).last
    assert_equal [true, @tipo_recibo.id, @user.id], [recibo.estado, recibo.tipo_factura_id, recibo.user_id]
    assert_equal 4_900.0, @facturas[0].reload.balance
  end

  test 'estado=false se rechaza: no se crea un recibo fantasma que mueva balances' do
    antes = estado
    [false, 'false', 0, '0'].each do |valor|
      estado_http, json = cobrar({ estado: valor })
      assert_equal 409, estado_http
      assert_equal 'cobro_invalido', json.dig('data', 'codigo')
    end
    assert_equal antes, estado
  end

  test 'tipo_factura_id distinto del configurado se rechaza' do
    antes = estado
    [@tipo_factura.id, 1, '17abc', 0].each do |valor|
      estado_http, = cobrar({ tipo_factura_id: valor })
      assert_equal 409, estado_http, valor.inspect
    end
    assert_equal antes, estado
    assert_equal 200, cobrar({ tipo_factura_id: @tipo_recibo.id.to_s, estado: 'true' }).first
  end

  test 'user_id y numero_recibo enviados por el cliente se ignoran (los define el servidor)' do
    assert_equal 200, cobrar({ user_id: 1, numero_recibo: 999_999, id: nil }).first
    recibo = RecibosIngreso.where(cliente_id: @cliente.id).last
    assert_equal @user.id, recibo.user_id
    refute_equal 999_999, recibo.numero_recibo
  end

  test 'no se puede sobreescribir un recibo existente ni fijar fecha ni ids de detalle' do
    assert_equal 200, cobrar.first
    existente = RecibosIngreso.where(cliente_id: @cliente.id).last
    antes = estado
    [{ id: existente.id }, { fecha_equivalente: '2020-01-01T10:00:00' }].each { |extra| assert_equal 409, cobrar(extra).first }
    d = cuerpo[:detalle_recibos][0].merge(id: 1, recibos_ingreso_id: existente.id)
    post '/recibos_ingresos', params: cuerpo.merge(detalle_recibos: [d]).to_json, headers: @headers
    assert_equal 409, response.status
    assert_equal antes, estado
  end

  test 'factura de otro cliente: 409 sin revelar su balance, aunque el balance esperado sea incorrecto' do
    @otro_cliente = Cliente.new(nombre: 'Otro', apellido: 'Cliente', telefono: '8091111111', sexo: 'M', direccion: 'x', balance: 900.0, limite_credito: 30, maximo_credito: 1000, vendedor_id: @user.id, estado: true)
    @otro_cliente.save!(validate: false)
    @ajena = CabeceraFactura.new(tipo_factura_id: @tipo_factura.id, user_id: @user.id, cliente_id: @otro_cliente.id, balance: 987.65, total_factura: 987.65, estado: true, pagada: false, tipo: 'venta')
    @ajena.save!(validate: false)
    d = { cabecera_factura_id: @ajena.id, deposito: 10, mora: 0, pago_total: false, descripcion: 'x', pago_a_tiempo: true, modo_mora: 'personalizada', mora_aplicable: 0, balance_esperado: 1.0 }
    post '/recibos_ingresos', params: payload_recibo([d], completar: false).to_json, headers: @headers
    assert_equal 409, response.status
    refute_match(/987/, response.body)
    assert_match(/no pertenece al cliente/, response.body)
    assert_equal 987.65, @ajena.reload.balance
  end

  test 'error de Firebase: el mensaje al cliente es generico (no filtra el texto de la excepcion)' do
    configurar_mora(-> { raise 'secreto-interno: https://firebase.example/credenciales?key=abc123' })
    estado_http, json = cobrar
    assert_equal 503, estado_http
    refute_match(/secreto|credenciales|abc123|firebase\.example/, response.body)
    assert_equal 'configuracion_mora_no_disponible', json.dig('data', 'codigo')
  end

  test 'la ruta de depuracion /ruta/test fue eliminada (404) y no consulta la base' do
    ["", "?fecha=2026-12-01", "?fecha=#{CGI.escape("x'; DROP TABLE recibos_ingresos; --")}"].each do |consulta|
      estado = begin
        get "/ruta/test#{consulta}", headers: @headers
        response.status
      rescue ActionController::RoutingError
        404
      end
      assert_equal 404, estado, consulta
    end
    assert ActiveRecord::Base.connection.table_exists?('recibos_ingresos')
    refute Rails.application.routes.routes.any? { |r| r.path.spec.to_s.include?('ruta/test') }
  end
end
