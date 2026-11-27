require 'test_helper'

class ConfiguracionesInventarioCosteoControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    uid = SecureRandom.uuid
    @user = User.create!(
      uid: uid, provider: 'email', email: "inventario-costeo-#{uid}@example.test", usuario: "inventario-costeo-#{uid}",
      nombre: 'Inventario', apellido: 'Costeo', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
    @permiso = Permiso.find_or_create_by!(descripcion: 'configuracion_inventario_costeo') do |record|
      record.nombre = 'Políticas de inventario y costeo'
      record.controlador = 'ConfiguracionesInventarioCosteo'
      record.mostrar_front = true
    end
  end

  test 'GET requiere sesión y permiso de lectura y devuelve el singleton' do
    get '/configuracion_inventario_costeo', as: :json
    assert_response :unauthorized

    sign_in @user
    get '/configuracion_inventario_costeo', as: :json
    assert_response :forbidden

    asignar_permiso('read_one')
    get '/configuracion_inventario_costeo', as: :json
    assert_response :success
    data = response.parsed_body.fetch('data')
    assert_equal 'promedio_ponderado_movil', data.dig('configuracion', 'metodo_costeo')
    assert_equal false, data.fetch('configuracion_completa')
    assert_equal 'no_disponible', data.fetch('estado_calculo')
    assert_equal false, data.dig('capacidades', 'costeo_compras_habilitado')
    assert_equal false, data.dig('capacidades', 'movimientos_fisicos_centralizados')
    assert_nil data.dig('configuracion', 'itbis_recuperable')
    assert_nil data.dig('configuracion', 'evento_salida_factura_adelantada')
    assert_equal %w[al_facturar al_conducir], data.dig('opciones', 'evento_salida_factura_adelantada').map { |opcion| opcion.fetch('value') }
    assert_includes data.fetch('diagnosticos').join(' '), 'factura adelantada'
    assert_includes data.fetch('diagnosticos').join(' '), 'no se aplican'
  end

  test 'guarda políticas parciales y mantiene el costeo deshabilitado' do
    sign_in @user
    asignar_permiso('read_one', 'update')

    put '/configuracion_inventario_costeo', params: {
      configuracion_inventario_costeo: {
        expected_revision: 0,
        itbis_recuperable: 'separar_credito_fiscal',
        cargos_indirectos: 'capitalizar_prorrateados',
        base_prorrateo: 'valor_compra',
        evento_salida_factura_adelantada: 'al_conducir'
      }
    }, as: :json

    assert_response :success
    data = response.parsed_body.fetch('data')
    assert_equal false, data.fetch('configuracion_completa')
    assert_equal 1, data.dig('configuracion', 'revision')
    assert_equal @user.id, data.dig('configuracion', 'actualizado_por_id')
    assert_equal 'valor_compra', data.dig('configuracion', 'base_prorrateo')
    assert_equal 'al_conducir', data.dig('configuracion', 'evento_salida_factura_adelantada')
    assert_equal false, data.dig('capacidades', 'costeo_compras_habilitado')
    assert_equal false, data.dig('capacidades', 'movimientos_fisicos_centralizados')

    get '/configuracion_inventario_costeo', headers: { 'X-Empresa-Id' => 'externa' }, as: :json
    assert_response :success
    assert_equal data.dig('configuracion', 'id'), response.parsed_body.dig('data', 'configuracion', 'id')
    assert_equal 1, ConfiguracionInventarioCosteo.count

    put '/configuracion_inventario_costeo', params: {
      configuracion_inventario_costeo: { expected_revision: 1, empresa_id: 'externa' }
    }, as: :json
    assert_response :unprocessable_entity
    assert_equal 1, ConfiguracionInventarioCosteo.count
  end

  test 'la política de factura adelantada admite solo opciones previstas y es necesaria para completar' do
    sign_in @user
    asignar_permiso('read_one', 'update')
    base = {
      expected_revision: 0,
      itbis_recuperable: 'separar_credito_fiscal',
      cargos_indirectos: 'registrar_como_gasto',
      devoluciones_compra: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores',
      inventario_negativo: 'bloquear'
    }

    put '/configuracion_inventario_costeo', params: {
      configuracion_inventario_costeo: base.merge(evento_salida_factura_adelantada: 'al_facturar')
    }, as: :json

    assert_response :success
    data = response.parsed_body.fetch('data')
    assert_equal true, data.fetch('configuracion_completa')
    assert_equal 'al_facturar', data.dig('configuracion', 'evento_salida_factura_adelantada')

    put '/configuracion_inventario_costeo', params: {
      configuracion_inventario_costeo: { expected_revision: 1, evento_salida_factura_adelantada: 'doble_descuento' }
    }, as: :json
    assert_response :unprocessable_entity
  end

  test 'rechaza enums no permitidos, campos desconocidos y revisión obsoleta' do
    sign_in @user
    asignar_permiso('read_one', 'update')

    atributos = { expected_revision: 0, itbis_recuperable: 'inventado' }
    put '/configuracion_inventario_costeo', params: { configuracion_inventario_costeo: atributos }, as: :json
    assert_response :unprocessable_entity
    assert_empty ConfiguracionInventarioCosteo.all

    put '/configuracion_inventario_costeo', params: {
      configuracion_inventario_costeo: { expected_revision: 0, campo_desconocido: true }
    }, as: :json
    assert_response :unprocessable_entity

    put '/configuracion_inventario_costeo', params: {
      configuracion_inventario_costeo: { expected_revision: 0, itbis_recuperable: 'incluir_en_costo' }
    }, as: :json
    assert_response :success

    put '/configuracion_inventario_costeo', params: {
      configuracion_inventario_costeo: { expected_revision: 0, itbis_recuperable: 'separar_credito_fiscal' }
    }, as: :json
    assert_response :conflict
  end

  private

  def asignar_permiso(*acciones)
    role = @user.roles.first || @user.roles.create!(nombre: 'Costeo', key: "costeo-#{SecureRandom.hex(4)}", descripcion: 'Permisos de costeo', estado: true)
    acciones.each do |descripcion|
      accion = Accion.find_or_create_by!(descripcion: descripcion, metodo: descripcion) do |record|
        record.nombre = descripcion
        record.mostrar_front = true
      end
      permiso_accion = PermisoAccion.find_or_create_by!(permiso: @permiso, accion: accion)
      role.roles_permisos_acciones.find_or_create_by!(permiso_accion: permiso_accion)
    end
  end
end
