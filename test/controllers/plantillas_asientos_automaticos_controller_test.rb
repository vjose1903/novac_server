require 'test_helper'

class PlantillasAsientosAutomaticosControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    uid = SecureRandom.uuid
    @user = User.create!(
      uid: uid, provider: 'email', email: "plantillas-#{uid}@example.test", usuario: "plantillas-#{uid}",
      nombre: 'Plantillas', apellido: 'Test', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
  end

  test 'exige sesión y permiso específico del módulo' do
    get plantillas_asientos_automaticos_url, as: :json
    assert_response :unauthorized

    sign_in @user
    get plantillas_asientos_automaticos_url, as: :json
    assert_response :forbidden
  end

  test 'cada endpoint requiere su propia acción aunque el usuario tenga lectura' do
    asignar_permiso('read_all', 'index')
    sign_in @user

    get plantillas_asientos_automaticos_url, as: :json
    assert_response :success
    get '/plantillas_asientos_automaticos/999999999', as: :json
    assert_response :forbidden
    asignar_permiso('read_one', 'show')
    get '/plantillas_asientos_automaticos/999999999', as: :json
    assert_response :not_found

    post plantillas_asientos_automaticos_url, params: {
      plantilla_asiento_automatico: { key: 'sin_permiso_create', nombre: 'Sin permiso', vigente_desde: '2026-01-01' }
    }, as: :json
    assert_response :forbidden

    patch '/plantillas_asientos_automaticos/1', params: { plantilla_asiento_automatico: { nombre: 'No' } }, as: :json
    assert_response :forbidden
    post '/plantillas_asientos_automaticos/1/publish', as: :json
    assert_response :forbidden
    post '/plantillas_asientos_automaticos/1/archive', as: :json
    assert_response :forbidden
    post '/plantillas_asientos_automaticos/1/new_version', params: { vigente_desde: '2026-07-01' }, as: :json
    assert_response :forbidden
  end

  test 'crea borrador y rechaza publicar una plantilla incompleta' do
    asignar_permiso('create', 'create')
    asignar_permiso('update', 'update')
    asignar_permiso('publish', 'publish')
    sign_in @user

    post plantillas_asientos_automaticos_url, params: {
      plantilla_asiento_automatico: { key: 'venta_test', nombre: 'Venta test', vigente_desde: '2026-01-01' }
    }, as: :json

    assert_response :created
    plantilla_id = response.parsed_body.dig('data', 'id')
    assert_equal false, PlantillaAsientoAutomatico.find(plantilla_id).estado

    patch "/plantillas_asientos_automaticos/#{plantilla_id}", params: {
      plantilla_asiento_automatico: { nombre: 'Borrador editado', estado: true, version: 99 }
    }, as: :json
    assert_response :ok
    actualizada = PlantillaAsientoAutomatico.find(plantilla_id)
    assert_equal 'Borrador editado', actualizada.nombre
    assert_equal 1, actualizada.version
    assert_not actualizada.estado

    post "/plantillas_asientos_automaticos/#{plantilla_id}/publish", as: :json
    assert_response :unprocessable_entity
    assert_equal false, PlantillaAsientoAutomatico.find(plantilla_id).estado
  end

  test 'la acción versionar exige su permiso y crea una copia en borrador' do
    asignar_permiso('version', 'new_version')
    sign_in @user
    publicada = PlantillaAsientoAutomatico.create!(
      key: "version_controller_#{SecureRandom.hex(3)}", nombre: 'Versión controller', version: 1,
      vigente_desde: Date.new(2026, 1, 1), estado: false, publicada_at: Time.current
    )

    post "/plantillas_asientos_automaticos/#{publicada.id}/new_version", params: { vigente_desde: '2026-07-01' }, as: :json

    assert_response :created
    nueva = PlantillaAsientoAutomatico.find(response.parsed_body.dig('data', 'id'))
    assert_equal publicada.key, nueva.key
    assert_equal 2, nueva.version
    assert_equal Date.new(2026, 7, 1), nueva.vigente_desde
    assert_not nueva.estado
  end

  test 'preview exige permiso propio y solo recibe el id de la factura' do
    sign_in @user
    post '/plantillas_asientos_automaticos/999/preview', params: { cabecera_factura_id: 10 }, as: :json
    assert_response :forbidden

    asignar_permiso('preview', 'preview')
    plantilla = PlantillaAsientoAutomatico.create!(
      key: "preview_#{SecureRandom.hex(3)}", nombre: 'Preview', version: 1,
      vigente_desde: Date.new(2026, 1, 1), estado: false
    )

    post "/plantillas_asientos_automaticos/#{plantilla.id}/preview",
      params: { cabecera_factura_id: 10, fecha: '2026-11-26' }, as: :json
    assert_response :unprocessable_entity
    assert_includes response.parsed_body['msg'].join(' '), 'Solo se permite enviar cabecera_factura_id'
  end

  test 'preview también exige permiso de lectura de la factura correspondiente' do
    asignar_permiso('preview', 'preview')
    sign_in @user
    plantilla = PlantillaAsientoAutomatico.create!(
      key: "preview_read_#{SecureRandom.hex(3)}", nombre: 'Preview read', version: 1,
      vigente_desde: Date.new(2026, 1, 1), estado: false
    )
    factura = CabeceraFactura.new(id: 91, estado: true, tipo: 'venta', is_nota: false, devuelta: 0)
    factura.define_singleton_method(:persisted?) { true }
    factura.tipo_factura = TipoFactura.new(key: 'venta_contado')
    facturas_scope = Object.new
    facturas_scope.define_singleton_method(:find_by) { |**_kwargs| factura }

    CabeceraFactura.stub(:includes, facturas_scope) do
      post "/plantillas_asientos_automaticos/#{plantilla.id}/preview",
        params: { cabecera_factura_id: 91 }, as: :json
      assert_response :not_found
      mensaje_sin_permiso = response.body

      asignar_permiso('read_one', 'show', permiso_descripcion: 'factura_venta')
      vista = Object.new
      vista.define_singleton_method(:evento_key_para!) { |_| 'factura_venta' }
      vista.define_singleton_method(:previsualizar) { |**_kwargs| { puede_contabilizar: false, lineas: [] } }
      Contabilidad::AsientosAutomaticos::Previsualizador.stub(:new, vista) do
        post "/plantillas_asientos_automaticos/#{plantilla.id}/preview",
          params: { cabecera_factura_id: 91 }, as: :json
        assert_response :success
      end
    end

    post "/plantillas_asientos_automaticos/#{plantilla.id}/preview",
      params: { cabecera_factura_id: 999_999_999 }, as: :json
    assert_response :not_found
    assert_equal mensaje_sin_permiso, response.body
  end

  private

  def asignar_permiso(accion_descripcion, metodo, permiso_descripcion: 'asiento_automatico')
    permiso = Permiso.find_or_create_by!(descripcion: permiso_descripcion) do |registro|
      registro.nombre = permiso_descripcion
      registro.controlador = permiso_descripcion == 'factura_venta' ? 'CabeceraFacturas' : 'PlantillasAsientosAutomaticos'
      registro.mostrar_front = true
    end
    accion = Accion.find_or_create_by!(descripcion: accion_descripcion, metodo: metodo) do |registro|
      registro.nombre = accion_descripcion
      registro.mostrar_front = true
    end
    permiso_accion = PermisoAccion.find_or_create_by!(permiso: permiso, accion: accion)
    role = @user.roles.first || @user.roles.create!(nombre: 'Plantillas Test', key: "plantillas-#{SecureRandom.hex(4)}", descripcion: 'Permiso de prueba', estado: true)
    role.roles_permisos_acciones.find_or_create_by!(permiso_accion: permiso_accion)
  end
end
