require 'test_helper'

class NotasCreditoComprasControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  self.fixture_table_names = []

  setup do
    host! 'localhost'
    uid = SecureRandom.uuid
    @user = User.create!(
      uid: uid, provider: 'email', email: "nota-compra-api-#{uid}@example.test", usuario: "nota-compra-api-#{uid}",
      nombre: 'API', apellido: 'Test', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
    ConfiguracionSistema.create!(singleton_key: ConfiguracionSistema::SINGLETON_KEY,
      firebase_empresa_id: "nota-compra-api-#{uid}", has_contabilidad: true)
    @permiso = Permiso.find_or_create_by!(descripcion: 'notas_credito_compras') do |record|
      record.nombre = 'Notas de crédito de compra'
      record.controlador = 'NotasCreditoCompras'
      record.mostrar_front = true
    end
    asignar_permiso('create', 'read_all', 'disponer')
    @auth_headers = @user.create_new_auth_token
  end

  test 'POST rechaza campos de estado contable controlados por el servidor' do
    NotasCreditoComprasController::CAMPOS_CONTROLADOS_POR_SERVIDOR.each do |campo|
      post '/notas_credito_compras', params: {
        nota_credito_compra: { idempotency_key: 'must-not-run', campo => true }
      }, headers: @auth_headers, as: :json

      assert_response :unprocessable_entity
      assert_includes response.parsed_body.fetch('msg').join(' '), 'calcula el servidor'
      assert_equal 0, NotaCreditoCompra.count
    end
  end

  test 'solo expone GET/POST de colección y POST de disposición, sin editar o borrar' do
    assert_equal({ controller: 'notas_credito_compras', action: 'index' },
      Rails.application.routes.recognize_path('/notas_credito_compras', method: :get))
    assert_equal({ controller: 'notas_credito_compras', action: 'create' },
      Rails.application.routes.recognize_path('/notas_credito_compras', method: :post))
    assert_equal({ controller: 'notas_credito_compras', action: 'disponer', id: '17' },
      Rails.application.routes.recognize_path('/notas_credito_compras/17/disponer', method: :post))

    %i[patch put delete].each do |method|
      assert_raises(ActionController::RoutingError) do
        Rails.application.routes.recognize_path('/notas_credito_compras/17', method: method)
      end
    end
  end

  private

  def asignar_permiso(*acciones)
    role = @user.roles.create!(nombre: 'Notas compra', key: "notas-compra-#{SecureRandom.hex(4)}",
      descripcion: 'Permisos de prueba', estado: true)
    acciones.each do |descripcion|
      accion = Accion.find_or_create_by!(descripcion: descripcion, metodo: descripcion) do |record|
        record.nombre = descripcion
        record.mostrar_front = true
      end
      permiso_accion = PermisoAccion.find_or_create_by!(permiso: @permiso, accion: accion)
      role.roles_permisos_acciones.create!(permiso_accion: permiso_accion)
    end
  end
end
