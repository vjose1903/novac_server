require 'test_helper'

class ConfiguracionesCierresAnualesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    uid = SecureRandom.uuid
    @user = User.create!(
      uid: uid, provider: 'email', email: "cierre-anual-#{uid}@example.test", usuario: "cierre-anual-#{uid}",
      nombre: 'Cierre', apellido: 'Anual', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
    @grupo_real = GrupoCuenta.create!(descripcion: "Real #{uid}", grupo: 910_000 + rand(10_000), origen: 'D', tipo: TipoGrupo.real, estado: true)
    @grupo_nominal = GrupoCuenta.create!(descripcion: "Nominal #{uid}", grupo: 920_000 + rand(10_000), origen: 'C', tipo: TipoGrupo.nominal, estado: true)
    @puente = crear_cuenta(@grupo_real, 'Puente')
    @acumulacion = crear_cuenta(@grupo_real, 'Acumulación')
    @nominal_a = crear_cuenta(@grupo_nominal, 'Ingreso A')
    @nominal_b = crear_cuenta(@grupo_nominal, 'Ingreso B')
    @cuenta_control = crear_cuenta(@grupo_nominal, 'Control nominal', is_control: true)
    @cuenta_inactiva = crear_cuenta(@grupo_real, 'Real inactiva', estado: false)
    @permiso = Permiso.find_or_create_by!(descripcion: 'configuracion_cierre_anual') do |record|
      record.nombre = 'Configuración cierre anual'
      record.controlador = 'ConfiguracionesCierresAnuales'
      record.mostrar_front = true
    end
  end

  test 'requiere sesión y permisos explícitos de lectura y edición' do
    get '/configuracion_cierre_anual', as: :json
    assert_response :unauthorized

    sign_in @user
    get '/configuracion_cierre_anual', as: :json
    assert_response :forbidden

    asignar_permiso('read_one')
    get '/configuracion_cierre_anual', as: :json
    assert_response :success
    assert_equal false, response.parsed_body.dig('data', 'configurada')
    assert_includes response.parsed_body.dig('data', 'diagnosticos'), 'No se ha registrado la configuración de cierre anual.'
    assert_response_config_options

    put '/configuracion_cierre_anual', params: { configuracion_cierre_anual: parametros_validos }, as: :json
    assert_response :forbidden
  end

  test 'guarda selección manual y expone configuración y opciones elegibles' do
    asignar_permiso('read_one', 'update')
    sign_in @user

    put '/configuracion_cierre_anual', params: { configuracion_cierre_anual: parametros_validos }, as: :json

    assert_response :success
    data = response.parsed_body.fetch('data')
    assert_equal true, data.fetch('configurada')
    assert_equal 'seleccion_manual', data.dig('configuracion', 'alcance_cuentas_nominales')
    assert_equal [@nominal_a.id], data.dig('configuracion', 'cuentas_nominales').map { |cuenta| cuenta['id'] }
    assert_equal 'periodo_original', data.dig('configuracion', 'fecha_reverso')
    assert_equal 'por_entidad', data.dig('configuracion', 'tratamiento_dimensiones')
    assert_equal 'incluir_saldo', data.dig('configuracion', 'nominal_inactiva')
    assert_equal @user.id, data.dig('configuracion', 'actualizado_por_id')
    assert_response_config_options
  end

  test 'todas las nominales rechaza lista manual y vacía relaciones anteriores' do
    asignar_permiso('read_one', 'update')
    sign_in @user
    put '/configuracion_cierre_anual', params: { configuracion_cierre_anual: parametros_validos }, as: :json
    assert_response :success

    put '/configuracion_cierre_anual', params: {
      configuracion_cierre_anual: parametros_validos.merge(alcance_cuentas_nominales: 'todas_nominales', cuentas_nominales_ids: [])
    }, as: :json

    assert_response :success
    assert_equal 'todas_nominales', response.parsed_body.dig('data', 'configuracion', 'alcance_cuentas_nominales')
    assert_empty response.parsed_body.dig('data', 'configuracion', 'cuentas_nominales')

    put '/configuracion_cierre_anual', params: {
      configuracion_cierre_anual: parametros_validos.merge(alcance_cuentas_nominales: 'todas_nominales')
    }, as: :json
    assert_response :unprocessable_entity
  end

  test 'rechaza cuentas no elegibles, repetidas, iguales o alcance desconocido' do
    asignar_permiso('read_one', 'update')
    sign_in @user
    invalidos = [
      parametros_validos.merge(cuenta_puente_id: @cuenta_control.id),
      parametros_validos.merge(cuenta_puente_id: @cuenta_inactiva.id),
      parametros_validos.merge(cuenta_puente_id: @acumulacion.id),
      parametros_validos.merge(cuentas_nominales_ids: [@nominal_a.id, @nominal_a.id]),
      parametros_validos.merge(cuentas_nominales_ids: [@cuenta_control.id]),
      parametros_validos.merge(cuentas_nominales_ids: [@puente.id]),
      parametros_validos.merge(fecha_reverso: 'fecha_inventada'),
      parametros_validos.merge(tratamiento_dimensiones: 'todos'),
      parametros_validos.merge(nominal_inactiva: 'ignorar'),
      parametros_validos.merge(alcance_cuentas_nominales: 'automatico')
    ]

    invalidos.each do |atributos|
      put '/configuracion_cierre_anual', params: { configuracion_cierre_anual: atributos }, as: :json
      assert_response :unprocessable_entity
    end
  end

  test 'payload sin campo obligatorio responde 422 en lugar de error interno' do
    asignar_permiso('read_one', 'update')
    sign_in @user

    put '/configuracion_cierre_anual', params: {
      configuracion_cierre_anual: parametros_validos.except(:cuenta_puente_id)
    }, as: :json

    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch('msg').join(' '), 'cuenta_puente_id'
  end

  test 'configuración inicial exige elegir cada política' do
    asignar_permiso('read_one', 'update')
    sign_in @user

    put '/configuracion_cierre_anual', params: {
      configuracion_cierre_anual: parametros_validos.except(:nominal_inactiva)
    }, as: :json

    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch('msg').join(' '), 'nominal_inactiva'
  end

  test 'PUT conserva políticas ya guardadas si se omiten y GET diagnostica políticas pendientes' do
    asignar_permiso('read_one', 'update')
    sign_in @user
    put '/configuracion_cierre_anual', params: { configuracion_cierre_anual: parametros_validos }, as: :json
    assert_response :success

    put '/configuracion_cierre_anual', params: {
      configuracion_cierre_anual: parametros_validos.except(:fecha_reverso)
    }, as: :json

    assert_response :success
    assert_equal 'periodo_original', response.parsed_body.dig('data', 'configuracion', 'fecha_reverso')

    ConfiguracionCierreAnual.find_by!(singleton_key: 'principal').update_column(:nominal_inactiva, nil)
    get '/configuracion_cierre_anual', as: :json
    assert_response :success
    assert_equal false, response.parsed_body.dig('data', 'configurada')
    assert response.parsed_body.dig('data', 'diagnosticos').any? { |mensaje| mensaje.include?('nominal inactiva') }
  end

  private

  def parametros_validos
    {
      cuenta_puente_id: @puente.id,
      cuenta_acumulacion_id: @acumulacion.id,
      alcance_cuentas_nominales: 'seleccion_manual',
      fecha_reverso: 'periodo_original',
      tratamiento_dimensiones: 'por_entidad',
      nominal_inactiva: 'incluir_saldo',
      cuentas_nominales_ids: [@nominal_a.id]
    }
  end

  def crear_cuenta(grupo, descripcion, is_control: false, estado: true)
    CuentaContable.create!(
      grupo_cuenta: grupo, descripcion: descripcion, codigo: "TEST-#{SecureRandom.hex(5)}", nivel: is_control ? 2 : 3,
      origen: grupo.origen, tipo: grupo.tipo, is_control: is_control, estado: estado
    )
  end

  def asignar_permiso(*acciones)
    role = @user.roles.first || @user.roles.create!(nombre: 'Cierre anual', key: "cierre-anual-#{SecureRandom.hex(4)}", descripcion: 'Permisos de prueba', estado: true)
    acciones.each do |descripcion|
      accion = Accion.find_or_create_by!(descripcion: descripcion, metodo: descripcion) do |record|
        record.nombre = descripcion
        record.mostrar_front = true
      end
      permiso_accion = PermisoAccion.find_or_create_by!(permiso: @permiso, accion: accion)
      role.roles_permisos_acciones.find_or_create_by!(permiso_accion: permiso_accion)
    end
  end

  def assert_response_config_options
    options = response.parsed_body.dig('data', 'opciones')
    assert_includes options.fetch('cuentas_puente').map { |cuenta| cuenta['id'] }, @puente.id
    assert_includes options.fetch('cuentas_acumulacion').map { |cuenta| cuenta['id'] }, @acumulacion.id
    assert_includes options.fetch('cuentas_nominales').map { |cuenta| cuenta['id'] }, @nominal_a.id
    refute_includes options.fetch('cuentas_nominales').map { |cuenta| cuenta['id'] }, @cuenta_control.id
    refute_includes options.fetch('cuentas_puente').map { |cuenta| cuenta['id'] }, @cuenta_inactiva.id
    assert_equal %w[periodo_original siguiente_periodo_abierto], options.dig('politicas', 'fecha_reverso').map { |item| item['value'] }
    assert options.dig('politicas', 'tratamiento_dimensiones').all? { |item| item['label'].present? && item['example'].present? }
    assert options.dig('politicas', 'nominal_inactiva').all? { |item| item['label'].present? && item['example'].present? }
  end
end
