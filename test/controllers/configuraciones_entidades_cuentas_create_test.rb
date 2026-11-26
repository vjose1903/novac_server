require 'test_helper'

class ConfiguracionesEntidadesCuentasCreateTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    uid = SecureRandom.uuid
    @user = User.create!(
      uid: uid, provider: 'email', email: "config-cuenta-#{uid}@example.test", usuario: "config-cuenta-#{uid}",
      nombre: 'Config', apellido: 'Cuenta', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
    @grupo = GrupoCuenta.create!(descripcion: "Config cuentas #{uid}", grupo: 980_000 + rand(10_000), origen: 'test', tipo: 'test', estado: true)
    @cuenta_raiz = crear_cuenta("Raíz #{uid}", is_control: true)
    @cuenta_auxiliar = crear_cuenta("Auxiliar #{uid}", is_control: false, cuenta_control: @cuenta_raiz)
    @cuenta_inactiva = crear_cuenta("Inactiva #{uid}", is_control: true, estado: false)
  end

  test 'requiere sesión y permiso create específico' do
    post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: parametros_validos }, as: :json
    assert_response :unauthorized

    sign_in @user
    post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: parametros_validos }, as: :json
    assert_response :forbidden
  end

  test 'GET opciones_alta exige permiso create y solo devuelve opciones faltantes' do
    get '/configuraciones_entidades_cuentas/opciones_alta', as: :json
    assert_response :unauthorized

    asignar_permiso_create
    sign_in @user
    crear_configuracion

    get '/configuraciones_entidades_cuentas/opciones_alta', as: :json

    assert_response :success
    data = response.parsed_body.fetch('data')
    refute data.fetch('opciones').any? { |opcion| opcion['entidad'] == 'cliente' && opcion['key'] == 'cobrar' }
    variantes_suplidor = data.fetch('opciones').select { |opcion| opcion['entidad'] == 'suplidor' && opcion['key'] == 'pagar' }
    assert_equal [false, true], variantes_suplidor.map { |opcion| opcion['is_nacional'] }.sort
    cuentas_raiz_ids = data.fetch('cuentas_raiz').map { |cuenta| cuenta['id'] }
    assert_includes cuentas_raiz_ids, @cuenta_raiz.id
    refute_includes cuentas_raiz_ids, @cuenta_auxiliar.id
    refute_includes cuentas_raiz_ids, @cuenta_inactiva.id
  end

  test 'GET opciones_alta marca como no disponibles variantes con configuración histórica ambigua' do
    asignar_permiso_create
    sign_in @user
    ConfiguracionEntidadCuenta.create!(
      descripcion: 'Configuración histórica', entidad: 'suplidor', key: 'pagar', is_nacional: nil,
      cuenta_contable: @cuenta_raiz, has_comun: true, has_individual: true, has_categoria: true,
      has_sub_categoria: false, agrupacion_default: 'categoria'
    )

    get '/configuraciones_entidades_cuentas/opciones_alta', as: :json

    assert_response :success
    variantes = response.parsed_body.fetch('data').fetch('opciones').select do |opcion|
      opcion['entidad'] == 'suplidor' && opcion['key'] == 'pagar'
    end
    assert_equal 2, variantes.length
    assert variantes.all? { |opcion| opcion['ambigua'] && !opcion['disponible'] && opcion['motivo'].present? }
  end

  test 'crea una configuración permitida y rechaza el duplicado natural' do
    asignar_permiso_create
    sign_in @user

    post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: parametros_validos }, as: :json
    assert_response :created
    creada = response.parsed_body.fetch('data')
    assert_equal 'cliente', creada.fetch('entidad')
    assert_equal 'cobrar', creada.fetch('key')
    assert_equal @cuenta_raiz.id, creada.fetch('cuenta_contable_id')

    post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: parametros_validos }, as: :json
    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch('msg'), 'Ya existe una configuración contable para esta entidad y clave.'
  end

  test 'permite las dos variantes multimoneda y las distingue en la clave natural' do
    asignar_permiso_create
    sign_in @user
    nacional = parametros_validos.merge(entidad: 'suplidor', key: 'pagar', is_nacional: true)
    extranjera = nacional.merge(is_nacional: false)

    post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: nacional }, as: :json
    assert_response :created
    post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: extranjera }, as: :json
    assert_response :created
    assert_equal [false, true], ConfiguracionEntidadCuenta.where(entidad: 'suplidor', key: 'pagar').order(:is_nacional).pluck(:is_nacional)

    post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: extranjera }, as: :json
    assert_response :unprocessable_entity
  end

  test 'rechaza crear variante multimoneda si existe una configuración histórica ambigua sin is_nacional' do
    asignar_permiso_create
    sign_in @user
    ConfiguracionEntidadCuenta.create!(
      descripcion: 'Configuración histórica', entidad: 'suplidor', key: 'pagar', is_nacional: nil,
      cuenta_contable: @cuenta_raiz, has_comun: true, has_individual: true, has_categoria: true,
      has_sub_categoria: false, agrupacion_default: 'categoria'
    )

    post configuraciones_entidades_cuentas_url,
      params: { configuracion_entidad_cuenta: parametros_validos.merge(entidad: 'suplidor', key: 'pagar', is_nacional: true) }, as: :json

    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch('msg'), 'Existe una configuración multimoneda histórica sin is_nacional; debe revisarse antes de agregar variantes.'
  end

  test 'rechaza entidad o clave desconocida y configuración de moneda ajena al catálogo' do
    asignar_permiso_create
    sign_in @user

    [
      parametros_validos.merge(entidad: 'desconocida'),
      parametros_validos.merge(key: 'desconocida'),
      parametros_validos.merge(is_nacional: false),
      parametros_validos.merge(entidad: 'suplidor', key: 'pagar').except(:is_nacional)
    ].each do |attrs|
      post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: attrs }, as: :json
      assert_response :unprocessable_entity
    end
  end

  test 'rechaza agrupación predeterminada deshabilitada y ausencia de agrupaciones' do
    asignar_permiso_create
    sign_in @user

    [
      parametros_validos.merge(has_categoria: false),
      parametros_validos.merge(has_individual: false, has_categoria: false, has_sub_categoria: false),
      parametros_validos.merge(has_categoria: 'true')
    ].each do |attrs|
      post configuraciones_entidades_cuentas_url, params: { configuracion_entidad_cuenta: attrs }, as: :json
      assert_response :unprocessable_entity
    end
  end

  test 'rechaza una cuenta auxiliar o una cuenta raíz inactiva' do
    asignar_permiso_create
    sign_in @user

    [@cuenta_auxiliar.id, @cuenta_inactiva.id].each do |cuenta_id|
      post configuraciones_entidades_cuentas_url,
        params: { configuracion_entidad_cuenta: parametros_validos.merge(cuenta_contable_id: cuenta_id) }, as: :json
      assert_response :unprocessable_entity
    end
  end

  test 'PATCH no permite cambiar la identidad natural entity/key/is_nacional' do
    asignar_permiso_create
    sign_in @user
    configuracion = crear_configuracion

    patch "/configuraciones_entidades_cuentas/#{configuracion.id}", params: { entidad: 'user' }, as: :json

    assert_response :conflict
    actualizada = ConfiguracionEntidadCuenta.find(configuracion.id)
    assert_equal ['cliente', 'cobrar', true], actualizada.attributes.values_at('entidad', 'key', 'is_nacional')
  end

  test 'PATCH solo permite cambiar a una cuenta raíz activa de control' do
    asignar_permiso_create
    sign_in @user
    configuracion = crear_configuracion

    [@cuenta_auxiliar.id, @cuenta_inactiva.id].each do |cuenta_id|
      patch "/configuraciones_entidades_cuentas/#{configuracion.id}",
        params: { cuenta_contable_id: cuenta_id }, as: :json
      assert_response :conflict
      assert_equal @cuenta_raiz.id, ConfiguracionEntidadCuenta.find(configuracion.id).cuenta_contable_id
    end
  end

  test 'PATCH no permite cambiar la cuenta raíz cuando la configuración ya tiene categorías relacionadas' do
    asignar_permiso_create
    sign_in @user
    configuracion = crear_configuracion
    CategoriaEntidadContable.create!(
      configuracion_entidad_cuenta: configuracion,
      cuenta_contable_control: @cuenta_raiz,
      cuenta_contable_auxiliar: @cuenta_auxiliar,
      descripcion: 'Categoría de prueba', entidad: configuracion.entidad, key: configuracion.key
    )

    patch "/configuraciones_entidades_cuentas/#{configuracion.id}",
      params: { cuenta_contable_id: @cuenta_inactiva.id }, as: :json

    assert_response :conflict
    assert_equal @cuenta_raiz.id, ConfiguracionEntidadCuenta.find(configuracion.id).cuenta_contable_id
  end

  private

  def parametros_validos
    {
      entidad: 'cliente', key: 'cobrar', is_nacional: true, cuenta_contable_id: @cuenta_raiz.id,
      has_comun: true, has_individual: true, has_categoria: true, has_sub_categoria: false,
      agrupacion_default: 'categoria'
    }
  end

  def crear_configuracion
    Contabilidad::ConfiguracionesEntidadesCuentas.new.crear!(atributos: parametros_validos)
  end

  def crear_cuenta(descripcion, is_control:, cuenta_control: nil, estado: true)
    CuentaContable.create!(
      grupo_cuenta: @grupo, cuenta_control: cuenta_control, descripcion: descripcion,
      codigo: "TEST-#{SecureRandom.hex(5)}", nivel: cuenta_control ? 2 : 1,
      origen: 'test', tipo: 'test', is_control: is_control, estado: estado
    )
  end

  def asignar_permiso_create
    permiso = Permiso.find_or_create_by!(descripcion: 'configuracion_entidad_cuenta') do |record|
      record.nombre = 'Configuración cuentas contables'
      record.controlador = 'ConfiguracionEntidadCuenta'
      record.mostrar_front = true
    end
    accion = Accion.find_or_create_by!(descripcion: 'create', metodo: 'create') do |record|
      record.nombre = 'crear'
      record.mostrar_front = true
    end
    permiso_accion = PermisoAccion.find_or_create_by!(permiso: permiso, accion: accion)
    role = @user.roles.first || @user.roles.create!(nombre: 'Config test', key: "config-#{SecureRandom.hex(4)}", descripcion: 'Permiso de prueba', estado: true)
    role.roles_permisos_acciones.find_or_create_by!(permiso_accion: permiso_accion)
  end
end
