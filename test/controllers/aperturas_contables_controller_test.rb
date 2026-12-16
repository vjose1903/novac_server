require 'test_helper'

class AperturasContablesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test 'consultar no concede captura, aprobación ni descarte' do
    token = SecureRandom.hex(6)
    user = User.create!(uid: SecureRandom.uuid, provider: 'email', email: "apertura-#{token}@example.test",
      usuario: "apertura-#{token}", nombre: 'Apertura', apellido: 'Prueba', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!')
    permiso = Permiso.find_or_create_by!(descripcion: 'apertura_contable') do |p|
      p.nombre = 'Apertura contable'
      p.controlador = 'AperturasContables'
      p.mostrar_front = true
    end
    accion = Accion.find_or_create_by!(descripcion: 'read_all', metodo: 'index') do |a|
      a.nombre = 'Consultar'
      a.mostrar_front = true
    end
    rol = user.roles.create!(nombre: 'Consulta apertura', key: "apertura-#{token}", descripcion: 'Prueba', estado: true)
    rol.roles_permisos_acciones.create!(permiso_accion: PermisoAccion.find_or_create_by!(permiso: permiso, accion: accion))
    sign_in user

    assert_no_difference('AperturaContable.count') do
      post '/aperturas_contables', params: { apertura_contable: { periodo_id: 1, asiento_ids: [1], request_key: 'x' } }, as: :json
      assert_response :forbidden
      get '/aperturas_contables/candidatos?periodo_id=1', headers: { 'Accept' => 'application/json' }
      assert_response :forbidden
      post '/aperturas_contables/1/approve', params: { apertura_contable: { request_key: 'y' } }, as: :json
      assert_response :forbidden
      post '/aperturas_contables/1/discard', params: { apertura_contable: { request_key: 'z', motivo: 'Prueba' } }, as: :json
      assert_response :forbidden
    end
  end
end
