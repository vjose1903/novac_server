require 'test_helper'

class PoliticaCosteoCompraControllerTest < ActionDispatch::IntegrationTest
  self.fixture_table_names = []

  test 'política de compra requiere sesión y permiso de compra' do
    skip 'Requiere una base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    c = ActiveRecord::Base.connection
    raise 'Base QA no identificada' unless c.select_value('select current_database()').start_with?('novac_qa_') &&
      c.select_value('select current_user') == 'qa_opening_runner' &&
      ENV['NOVAC_QA_PG_ADDRESS'].present? && c.select_value('select inet_server_addr()::text') == ENV['NOVAC_QA_PG_ADDRESS']

    uid = SecureRandom.uuid
    user = User.create!(uid: uid, provider: 'email', email: "qa-#{uid}@example.test", usuario: "qa-#{uid}",
      nombre: 'QA', apellido: 'Test', sexo: 'i', telefono: '0000000000', fecha_nacimiento: Date.new(1990, 1, 1),
      estado: true, password: 'Password123!')
    ConfiguracionSistema.find_or_create_by!(singleton_key: 'principal') { |cfg| cfg.firebase_empresa_id = 'qa'; cfg.has_contabilidad = true }
    ConfiguracionInventarioCosteo.find_or_initialize_by(singleton_key: 'principal').update!(
      cargos_indirectos: 'capitalizar_prorrateados', base_prorrateo: 'asignacion_manual', itbis_recuperable: 'por_linea_explicita', revision: 1)
    path = '/cabecera_facturas/custom/politica_costeo_compra'
    get path, as: :json
    assert_response :unauthorized
    get path, headers: user.reload.create_new_auth_token, as: :json
    assert_response :forbidden

    permiso = Permiso.find_or_create_by!(descripcion: 'factura_compra') do |p|
      p.nombre = 'Compra QA'
      p.controlador = 'CabeceraFacturas'
      p.mostrar_front = true
    end
    accion = Accion.find_or_create_by!(descripcion: 'create') { |a| a.nombre = 'Crear'; a.metodo = 'create'; a.mostrar_front = true }
    rol = user.roles.create!(nombre: 'QA', key: "qa-#{uid}", descripcion: 'QA', estado: true)
    rol.roles_permisos_acciones.create!(permiso_accion: PermisoAccion.find_or_create_by!(permiso: permiso, accion: accion))
    get path, headers: user.reload.create_new_auth_token, as: :json
    assert_response :success
    assert_equal({ 'cargos_indirectos' => 'capitalizar_prorrateados', 'base_prorrateo' => 'asignacion_manual',
      'itbis_recuperable' => 'por_linea_explicita' },
      response.parsed_body.fetch('data'))

    rol.roles_permisos_acciones.delete_all
    accion_actualizar = Accion.find_or_create_by!(descripcion: 'update') { |a| a.nombre = 'Editar'; a.metodo = 'update'; a.mostrar_front = true }
    rol.roles_permisos_acciones.create!(permiso_accion: PermisoAccion.find_or_create_by!(permiso: permiso, accion: accion_actualizar))
    get path, headers: user.reload.create_new_auth_token, as: :json
    assert_response :success
    assert_equal 'asignacion_manual', response.parsed_body.dig('data', 'base_prorrateo')
  end
end
