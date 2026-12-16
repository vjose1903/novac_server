require 'test_helper'

class PeriodosFiscalesCierreAnualControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    uid = SecureRandom.uuid
    @user = User.create!(
      uid: uid, provider: 'email', email: "cierre-periodo-#{uid}@example.test", usuario: "cierre-periodo-#{uid}",
      nombre: 'Cierre', apellido: 'Fiscal', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
    @periodo = PeriodoFiscal.create!(fecha_inicio: Date.new(2026, 1, 1), fecha_cierre: Date.new(2026, 12, 31), estado: true, is_open: true)
    @permiso = Permiso.find_or_create_by!(descripcion: 'periodo_fiscal') do |record|
      record.nombre = 'Período fiscal'
      record.controlador = 'PeriodoFiscal'
      record.mostrar_front = true
    end
  end

  test 'cada transición anual exige su permiso específico' do
    sign_in @user
    asignar_permiso('close_year')

    post "/periodos_fiscales/#{@periodo.id}/reopen_year", params: { motivo: 'Corrección', request_key: 'reopen-unauthorized' }, as: :json

    assert_response :forbidden
    assert_includes response.parsed_body.fetch('msg').join(' '), 'permiso'

    post "/periodos_fiscales/#{@periodo.id}/reverse_close", params: { motivo: 'Ajuste', request_key: 'reverse-unauthorized' }, as: :json
    assert_response :forbidden

    asignar_permiso('reopen_year')
    @user.roles.first.roles_permisos_acciones.joins(permiso_accion: :accion)
      .where(acciones: { descripcion: 'close_year' }).delete_all
    post "/periodos_fiscales/#{@periodo.id}/close_year", params: { motivo: 'Cierre', request_key: 'close-other-permission' }, as: :json
    assert_response :forbidden
  end

  test 'las rutas mutantes exigen su permiso específico antes de escribir' do
    sign_in @user
    asignar_permiso('close_year')
    operaciones = [
      [:post, '/periodos_fiscales', { fecha_inicio: '2027-01-01', fecha_cierre: '2027-12-31' }],
      [:patch, "/periodos_fiscales/#{@periodo.id}", { estado: false }],
      [:delete, "/periodos_fiscales/#{@periodo.id}", {}],
      [:post, '/periodos_fiscales/custom/open_new_periodo', {}],
      [:post, "/periodos_fiscales/#{@periodo.id}/open_month", { mes: 1 }],
      [:post, "/periodos_fiscales/#{@periodo.id}/close_month", { mes: 1, motivo: 'Cierre' }],
      [:post, "/periodos_fiscales/#{@periodo.id}/reopen_month", { mes: 1 }],
      [:post, "/periodos_fiscales/#{@periodo.id}/reopen_year", {}],
      [:post, "/periodos_fiscales/#{@periodo.id}/reverse_close", {}]
    ]
    assert_no_difference(['PeriodoFiscal.count', 'TransicionMensualPeriodoFiscal.count', 'CierreAnual.count']) do
      operaciones.each do |metodo, ruta, parametros|
        public_send(metodo, ruta, params: parametros, as: :json)
        assert_response :forbidden, "#{metodo} #{ruta}"
      end
    end

    asignar_permiso('open_new_periodo')
    PeriodoFiscal.stub(:open_new_periodo, Response.new) do
      post '/periodos_fiscales/custom/open_new_periodo', as: :json
    end
    assert_response :success
  end

  test 'un período con historial no se elimina ni desactiva y conserva al usuario cerrador' do
    @periodo.update!(usuario_cerrador: @user)
    sign_in @user
    asignar_permiso('destroy')

    assert_no_difference(['PeriodoFiscal.count', 'User.count']) do
      delete "/periodos_fiscales/#{@periodo.id}", as: :json
      assert_response :conflict
    end
    assert_equal @user.id, @periodo.reload.usuario_cerrador_id
    refute @periodo.update(estado: false)
    assert_equal true, @periodo.reload.estado
    assert User.exists?(@user.id)
  end

  test 'rechaza campos extra en el body antes de ejecutar la operación' do
    sign_in @user
    asignar_permiso('close_year')

    post "/periodos_fiscales/#{@periodo.id}/close_year", params: {
      motivo: 'Cierre', request_key: 'close-strict', fecha: '2026-12-31', estado: true
    }, as: :json

    assert_response :bad_request
    assert_includes response.parsed_body.fetch('msg').join(' '), 'Solo se permiten'
  end

  test 'responde DTO allowlist para la operación sin exponer snapshot ni datos privados' do
    sign_in @user
    asignar_permiso('close_year')
    operacion = CierreAnual.create!(
      periodo_fiscal: @periodo, actor: @user, generacion: 1, request_key: 'close-dto',
      request_fingerprint: 'fingerprint', accion: 'close_year', estado: 'cerrado', motivo: 'Cierre autorizado',
      configuracion_snapshot: { cuenta_puente: { id: 20, codigo: 'P-20' }, fecha_reverso: 'periodo_original' },
      fecha_aplicacion: Date.new(2026, 12, 31)
    )
    servicio = Object.new
    servicio.define_singleton_method(:ejecutar) { |**_args| operacion }

    Contabilidad::CierreAnual.stub(:new, servicio) do
      post "/periodos_fiscales/#{@periodo.id}/close_year", params: { motivo: 'Cierre autorizado', request_key: 'close-dto' }, as: :json
    end

    assert_response :success
    assert_equal %w[motivo request_key], request.request_parameters.keys.sort
    dto = response.parsed_body.fetch('data')
    assert_equal %w[accion asientos estado fecha_aplicacion generacion id periodo_fiscal_id reversa_de_id], dto.keys.sort
    assert_equal operacion.id, dto.fetch('id')
    assert_equal @periodo.id, dto.fetch('periodo_fiscal_id')
    assert_equal [], dto.fetch('asientos')
    refute dto.key?('configuracion_snapshot')
    refute dto.key?('request_fingerprint')
  end

  test 'listado proyecta el cierre vigente y sus acciones sin cargar el snapshot' do
    cierre = CierreAnual.create!(
      periodo_fiscal: @periodo, actor: @user, generacion: 1, request_key: 'close-list',
      request_fingerprint: 'fingerprint-list', accion: 'close_year', estado: 'cerrado', motivo: 'Cierre',
      configuracion_snapshot: { cuenta_puente: { id: 20 }, fecha_reverso: 'siguiente_periodo_abierto' },
      fecha_aplicacion: Date.new(2026, 12, 31)
    )
    periodos = PeriodoFiscal.where(id: @periodo.id).includes(PeriodoFiscal.models_includes).to_a
    serialized = fast_serialize_parser(periodos, { all: true }).first
    cierre_preloaded = periodos.first.association(:cierre_anual_vigente).target

    assert_predicate periodos.first.association(:cierre_anual_vigente), :loaded?
    assert_predicate cierre_preloaded.association(:reversiones), :loaded?
    assert_equal cierre.id, serialized.dig(:cierre_anual, :id)
    assert_equal 'siguiente_periodo_abierto', serialized.dig(:cierre_anual, :fecha_reverso)
    assert_equal false, serialized.dig(:cierre_anual, :puede_reabrir)
    assert_equal true, serialized.dig(:cierre_anual, :puede_reversar)
    refute serialized.dig(:cierre_anual).key?(:configuracion_snapshot)
  end

  private

  def asignar_permiso(accion_descripcion)
    role = @user.roles.first || @user.roles.create!(nombre: 'Períodos fiscales', key: "periodo-#{SecureRandom.hex(4)}", descripcion: 'Permisos de prueba', estado: true)
    accion = Accion.find_or_create_by!(descripcion: accion_descripcion, metodo: accion_descripcion) do |record|
      record.nombre = accion_descripcion
      record.mostrar_front = true
    end
    permiso_accion = PermisoAccion.find_or_create_by!(permiso: @permiso, accion: accion)
    role.roles_permisos_acciones.find_or_create_by!(permiso_accion: permiso_accion)
  end
end
