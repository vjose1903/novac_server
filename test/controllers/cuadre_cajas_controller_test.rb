require 'test_helper'
require_relative '../support/cobros_helper'

# Reescrito en sitio desde el scaffold personalizado (conserva el historial): ahora con sesion por token real, datos propios sin
# fixtures y con las reglas vigentes del controlador (create 200, prepare sin crear fila, destroy 200, update de un cuadre enviado
# -> 409 salvo observaciones, y editable tras reabrirlo).
class CuadreCajasControllerTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros
    @headers = @user.create_new_auth_token.merge('Content-Type' => 'application/json')
    @divisa = Divisa.create!(nombre: 'Peso controller test', simbolo: 'DOP', estado: true, is_principal: true, current_tasa: 1)
    @cuadres = []
  end

  teardown do
    CuadreCaja.where(id: @cuadres).destroy_all
    CuadreCaja.where(user_id: @user.id).destroy_all
    @divisa.destroy
    if @rol_cuadre_prueba
      RolPermisoAccion.where(role_id: @rol_cuadre_prueba.id).delete_all
      ActiveRecord::Base.connection.execute("DELETE FROM users_roles WHERE role_id = #{@rol_cuadre_prueba.id}")
      @rol_cuadre_prueba.destroy!
    end
    @permiso_accion_cuadre_prueba&.destroy!
    @accion_cuadre_prueba&.destroy!
    @permiso_cuadre_prueba&.destroy!
    limpiar_cobros
  end

  test 'sin sesion todas las acciones responden 401' do
    get '/cuadre_cajas', headers: { 'Content-Type' => 'application/json' }
    assert_equal 401, response.status
    post '/cuadre_cajas', headers: { 'Content-Type' => 'application/json' }, params: detailed_params('2026-07-26').to_json
    assert_equal 401, response.status
    assert_equal 0, CuadreCaja.where(closing_date: '2026-07-26').count
  end

  test 'index con sesion lista los cuadres y el creado aparece' do
    id = crear('2026-07-24')
    get '/cuadre_cajas', headers: @headers
    assert_equal 200, response.status
    assert_includes JSON.parse(response.body)['data'].map { |c| c['id'] }, id
  end

  test 'create crea exactamente un cuadre y lo deja enviado' do
    assert_difference('CuadreCaja.count', 1) do
      post '/cuadre_cajas', headers: @headers, params: detailed_params('2026-07-26').to_json
    end
    assert_equal 200, response.status, response.body
    @cuadres << (id = JSON.parse(response.body)['data']['id'])
    cuadre = CuadreCaja.find(id)
    assert_equal 'submitted', cuadre.status
    assert_equal Date.new(2026, 7, 26), cuadre.closing_date
    assert_equal 1, cuadre.denominaciones.count
    assert_equal 1, cuadre.movimientos.count
  end

  test 'prepare no crea ningun cuadre' do
    assert_no_difference('CuadreCaja.count') do
      post '/cuadre_cajas/prepare', headers: @headers, params: { closing_date: '2026-07-27' }.to_json
    end
    assert_equal 200, response.status, response.body
  end

  test 'system_income_preview responde 200 sin crear cuadre y exige la fecha' do
    assert_no_difference('CuadreCaja.count') do
      get '/cuadre_cajas/system_income_preview', headers: @headers, params: { closing_date: '2026-07-27' }
    end
    assert_equal 200, response.status, response.body
    get '/cuadre_cajas/system_income_preview', headers: @headers
    assert_equal 409, response.status
  end

  test 'show devuelve el cuadre y 404 si no existe' do
    id = crear('2026-07-25')
    get "/cuadre_cajas/#{id}", headers: @headers
    assert_equal 200, response.status
    assert_equal id, JSON.parse(response.body)['data']['id']
    get '/cuadre_cajas/999999999', headers: @headers
    assert_equal 404, response.status
  end

  test 'update de un cuadre enviado con datos del cierre responde 409 y no lo modifica' do
    id = crear('2026-07-23')
    antes = CuadreCaja.find(id).updated_at
    patch "/cuadre_cajas/#{id}", headers: @headers, params: detailed_params('2026-07-23', 250).to_json
    assert_equal 409, response.status, response.body
    cuadre = CuadreCaja.find(id)
    assert_equal 'submitted', cuadre.status
    assert_equal antes.to_i, cuadre.updated_at.to_i
    assert_equal 100, cuadre.movimientos.first.amount.to_i
  end

  test 'update permitido: solo observaciones en un cuadre enviado, y datos completos tras reabrirlo' do
    conceder_reapertura
    id = crear('2026-07-22')
    patch "/cuadre_cajas/#{id}", headers: @headers, params: { cuadre_caja: { notes: 'Revisado' } }.to_json
    assert_equal 200, response.status, response.body
    assert_equal 'Revisado', CuadreCaja.find(id).notes

    post "/cuadre_cajas/#{id}/reopen", headers: @headers, params: { reason: 'Correccion' }.to_json
    assert_equal 200, response.status, response.body
    assert_equal 'reopened', CuadreCaja.find(id).status
    patch "/cuadre_cajas/#{id}", headers: @headers, params: detailed_params('2026-07-22', 250).to_json
    assert_equal 200, response.status, response.body
    assert_equal 250, CuadreCaja.find(id).movimientos.first.amount.to_i
  end

  test 'destroy borra el cuadre con 200 (no 204) y un id inexistente da 404' do
    id = crear('2026-07-21')
    assert_difference('CuadreCaja.count', -1) do
      delete "/cuadre_cajas/#{id}", headers: @headers
    end
    assert_equal 200, response.status, response.body
    delete "/cuadre_cajas/#{id}", headers: @headers
    assert_equal 404, response.status
  end

  private

  def conceder_reapertura
    permiso = Permiso.find_or_create_by!(descripcion: 'cuadre_caja') do |record|
      record.nombre = 'Cuadres caja'
    end
    @permiso_cuadre_prueba = permiso if permiso.previously_new_record?
    accion = Accion.find_or_create_by!(descripcion: 'reopen') do |record|
      record.nombre = 'Reabrir cuadre'
      record.metodo = 'reopen'
    end
    @accion_cuadre_prueba = accion if accion.previously_new_record?
    permiso_accion = PermisoAccion.find_or_create_by!(permiso: permiso, accion: accion)
    @permiso_accion_cuadre_prueba = permiso_accion if permiso_accion.previously_new_record?
    @rol_cuadre_prueba = @user.roles.create!(
      nombre: "Cuadre #{SecureRandom.hex(4)}", descripcion: 'Prueba de reapertura', estado: true
    )
    @rol_cuadre_prueba.roles_permisos_acciones.create!(permiso_accion: permiso_accion)
  end

  def crear(fecha)
    post '/cuadre_cajas', headers: @headers, params: detailed_params(fecha).to_json
    assert_equal 200, response.status, response.body
    id = JSON.parse(response.body)['data']['id']
    @cuadres << id
    id
  end

  def detailed_params(closing_date, monto = 100)
    {
      cuadre_caja: {
        closing_date: closing_date,
        user_id: @user.id,
        denominaciones: [{ denomination_type: 'bill', divisa_id: @divisa.id, denomination_value: 100, quantity: 1 }],
        movimientos: [{ movement_group: 'other_payment_methods', payment_method: 'card', description: 'Tarjeta', amount: monto }]
      }
    }
  end
end
