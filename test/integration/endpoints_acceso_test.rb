require 'test_helper'
require_relative '../support/cobros_helper'

# Reemplazo de los scaffolds generados de test/controllers (ver docs/tests-scaffold-clasificacion.md). Los scaffolds llamaban a los
# endpoints SIN sesion y con accesores de fixtures inexistentes; la API exige sesion (401 sin ella). Aqui, con el helper de tokens
# de las pruebas de integracion y sin fixtures, se fija el contrato vigente: sin sesion 401, con sesion el listado responde 200 y un
# id inexistente 404. Los endpoints con comportamiento defectuoso conocido NO se fijan aqui (se documentan en la clasificacion).
class EndpointsAccesoTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  # Recursos con controlador, ruta y tabla vigentes cuyo index responde 200 con sesion (cabecera_facturas requiere que el tipo de
  # factura tenga descripcion: ver setup).
  LISTADOS = %w[articulos cabecera_conduces cabecera_facturas clientes commertial_approval_receptions costo_fletes cuadre_cajas detalle_facturas
                detalles_facturas_notas ecf_receptions facturas_aplicadas historico_produccions imagenes mantenimiento_articulos marcas
                modelos movimientos_inventarios notas producciones provincias recibos_ingresos secuencia_comprobantes suplidores
                tipo_articulos tipo_facturas vehiculos].freeze
  # show de un id inexistente: 404 (vehiculos responde 200 con data nil: ver clasificacion; tipo_articulos no tiene show).
  SHOW_404 = (LISTADOS - %w[vehiculos tipo_articulos]).freeze
  # Escrituras sin sesion: 401 (los demas devuelven 404 sin sesion porque la ruta/accion no existe).
  ESCRITURA_401 = (LISTADOS - %w[commertial_approval_receptions ecf_receptions tipo_articulos]).freeze
  # Sin sesion el borrado de estos dos responde 404 (la ruta DELETE no existe); no es un 401.
  BORRADO_SIN_RUTA = %w[notas cabecera_facturas].freeze
  # Borrado de un id inexistente con sesion: 404, salvo recibos_ingresos que exige permiso de borrado (403).
  BORRADO_INEXISTENTE = Hash.new(404).merge('recibos_ingresos' => 403).freeze

  setup do
    crear_base_cobros
    @descripcion_original = @tipo_factura.descripcion
    @tipo_factura.update_columns(descripcion: 'venta de prueba') # el serializer de cabecera_facturas exige tipo_factura.descripcion
    @headers = @user.create_new_auth_token.merge('Content-Type' => 'application/json')
    @sin_sesion = { 'Content-Type' => 'application/json' }
  end
  teardown do
    TipoFactura.where(id: @tipo_factura.id).update_all(descripcion: @descripcion_original)
    limpiar_cobros
  end

  test 'sin sesion: el listado de cada recurso responde 401' do
    LISTADOS.each do |recurso|
      get "/#{recurso}", headers: @sin_sesion
      assert_equal 401, response.status, "GET /#{recurso}"
    end
  end

  test 'con sesion: el listado de cada recurso responde 200' do
    LISTADOS.each do |recurso|
      get "/#{recurso}", headers: @headers
      assert_equal 200, response.status, "GET /#{recurso}"
    end
  end

  test 'sin sesion: show, creacion y borrado responden 401 y no crean ni borran nada' do
    marcas = Marca.count
    ESCRITURA_401.each do |recurso|
      get "/#{recurso}/999999999", headers: @sin_sesion
      assert_equal 401, response.status, "GET /#{recurso}/:id"
      post "/#{recurso}", headers: @sin_sesion, params: {}.to_json
      assert_equal 401, response.status, "POST /#{recurso}"
      delete "/#{recurso}/999999999", headers: @sin_sesion
      assert_equal BORRADO_SIN_RUTA.include?(recurso) ? 404 : 401, response.status, "DELETE /#{recurso}/:id"
    end
    assert_equal marcas, Marca.count
  end

  test 'con sesion: un id inexistente responde 404 en show y en borrado' do
    SHOW_404.each do |recurso|
      get "/#{recurso}/999999999", headers: @headers
      assert_equal 404, response.status, "GET /#{recurso}/:id"
      delete "/#{recurso}/999999999", headers: @headers
      assert_equal BORRADO_INEXISTENTE[recurso], response.status, "DELETE /#{recurso}/:id"
    end
  end

  test 'documentos_de_identidad/persona (ruta propia hacia application#getPersonasOfDocumento) exige sesion y devuelve la persona' do
    get '/documentos_de_identidad/persona', headers: @sin_sesion, params: { filter_value: 'x' }
    assert_equal 401, response.status
    get '/documentos_de_identidad/persona', headers: @headers, params: { filter_value: 'sin-coincidencias' }
    assert_equal 200, response.status
    assert_empty JSON.parse(response.body)['data']

    documento = DocumentoDeIdentidad.create!(documento: '00199999991', descripcion: 'cedula', principal: true, origen: @cliente, cliente_id: @cliente.id)
    begin
      get '/documentos_de_identidad/persona', headers: @headers, params: { filter_value: '00199999991' }
      assert_equal 200, response.status, response.body
      data = JSON.parse(response.body)['data']
      assert_equal 1, data.size
      assert_equal @cliente.id, data.first['persona']['id']
      assert_equal 'Cliente', data.first['persona']['nombre']
    ensure
      documento.destroy
    end
  end

  test 'cabecera_facturas: sin sesion 401; con sesion index y show responden 200 con el tipo de factura' do
    get "/cabecera_facturas/#{@facturas.first.id}", headers: @sin_sesion
    assert_equal 401, response.status
    get '/cabecera_facturas', headers: @headers
    assert_equal 200, response.status, response.body
    assert_includes JSON.parse(response.body)['data'].map { |f| f['id'] }, @facturas.first.id
    get "/cabecera_facturas/#{@facturas.first.id}", headers: @headers
    assert_equal 200, response.status, response.body
    data = JSON.parse(response.body)['data']
    assert_equal @facturas.first.id, data['id']
    assert_equal 'Venta De Prueba', data['tipo_factura']
  end

  test 'config_articulos: show y PATCH con sesion, 401 sin sesion y 404 si no existe' do
    config = ConfigArticulo.create!(porciento_ganancia: 10)
    begin
      get "/config_articulos/#{config.id}", headers: @sin_sesion
      assert_equal 401, response.status
      get "/config_articulos/#{config.id}", headers: @headers
      assert_equal 200, response.status, response.body
      assert_equal 10.0, JSON.parse(response.body)['data']['porciento_ganancia']

      patch "/config_articulos/#{config.id}", headers: @sin_sesion, params: { porciento_ganancia: 99 }.to_json
      assert_equal 401, response.status
      assert_equal 10.0, config.reload.porciento_ganancia
      patch "/config_articulos/#{config.id}", headers: @headers, params: { porciento_ganancia: 25 }.to_json
      assert_equal 200, response.status, response.body
      assert_equal 25.0, config.reload.porciento_ganancia

      configs = ConfigArticulo.count
      get '/config_articulos/999999999', headers: @headers
      assert_equal 404, response.status
      patch '/config_articulos/999999999', headers: @headers, params: { porciento_ganancia: 25 }.to_json
      assert_equal 404, response.status
      assert_equal configs, ConfigArticulo.count
    ensure
      ConfigArticulo.where(id: config.id).delete_all
    end
  end

  # CRUD completo (scaffold corregido) de un catalogo simple: marcas.
  test 'marcas: crear, mostrar, actualizar y borrar con sesion' do
    post '/marcas', headers: @headers, params: { descripcion: 'Marca de prueba' }.to_json
    assert_equal 201, response.status, response.body
    id = JSON.parse(response.body)['id']
    begin
      assert_equal 'Marca de prueba', Marca.find(id).descripcion
      get "/marcas/#{id}", headers: @headers
      assert_equal 200, response.status, response.body
      patch "/marcas/#{id}", headers: @headers, params: { descripcion: 'Marca editada' }.to_json
      assert_equal 200, response.status, response.body
      assert_equal 'Marca editada', Marca.find(id).descripcion
      delete "/marcas/#{id}", headers: @headers
      assert_equal 200, response.status, response.body
      assert_nil Marca.find_by(id: id)
    ensure
      Marca.where(id: id).delete_all
    end
  end
end
