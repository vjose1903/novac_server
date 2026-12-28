class ConciliacionesBancariasController < ApplicationController
  before_action :authorize_action!

  def index
    render json: { data: servicio.listar(cuenta_bancaria_id: params[:cuenta_bancaria_id], estado: params[:estado]), msg: [] }, status: :ok
  end

  def show
    render json: { data: servicio.consultar(params[:id]), msg: [] }, status: :ok
  rescue ActiveRecord::RecordNotFound => error
    render_error(error)
  end

  def candidatos
    render json: { data: servicio.candidatos(params[:id]), msg: [] }, status: :ok
  rescue ActiveRecord::RecordNotFound => error
    render_error(error)
  end

  def create
    data = servicio.crear!(atributos: parametros_conciliacion, actor: current_user)
    render json: { data: data, msg: ['Conciliación bancaria abierta correctamente.'] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def partidas
    data = servicio.agregar_partida!(conciliacion_id: params[:id], atributos: parametros_partida, actor: current_user)
    render json: { data: data, msg: ['Partida del extracto registrada.'] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def importar_partidas
    confirmar = params[:confirmar]
    unless [true, false, 'true', 'false'].include?(confirmar)
      return render json: { data: nil, msg: ['Indique confirmar como booleano.'] }, status: :unprocessable_entity
    end
    data = Contabilidad::ImportadorExtractoBancario.new.ejecutar!(conciliacion_id: params[:id],
      csv: params[:csv], request_key: params[:request_key], confirmar: confirmar == true || confirmar == 'true', actor: current_user)
    render json: { data: data, msg: [] }
  rescue Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid => error
    render_error(error)
  end

  def transitos
    render json: { data: Contabilidad::TransitosBancarios.new.listar(id: params[:id]), msg: [] }
  rescue ActiveRecord::RecordNotFound => error
    render_error(error)
  end

  def registrar_transito
    datos = params.permit(:detalle_asiento_contable_id, :tipo, :motivo, :request_key).to_h.symbolize_keys
    data = Contabilidad::TransitosBancarios.new.registrar!(id: params[:id], atributos: datos, actor: current_user)
    render json: { data: data, msg: [] }, status: :created
  rescue Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordNotFound => error
    render_error(error)
  end

  def cargos_candidatos
    data = Contabilidad::IdentificadorCargosBancarios.new.candidatos(id: params[:id], partida_id: params[:partida_id])
    render json: { data: data, msg: [] }
  rescue Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordNotFound => error
    render_error(error)
  end

  def identificar_cargo
    datos = params.permit(:tipo, :motivo, :request_key, :detalle_asiento_contable_id).to_h.symbolize_keys
    data = Contabilidad::IdentificadorCargosBancarios.new.registrar!(id: params[:id], partida_id: params[:partida_id],
      atributos: datos, actor: current_user)
    render json: { data: data, msg: ['Cargo bancario identificado y conciliado.'] }, status: :created
  rescue Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
    render_error(error)
  end

  def match
    if params[:detalle_ids].present?
      data = servicio.emparejar_grupo!(conciliacion_id: params[:id], partida_id: params[:partida_id],
        detalle_ids: params[:detalle_ids], actor: current_user)
    else
      detalle_id = params.require(:detalle_asiento_contable_id)
      data = servicio.emparejar!(conciliacion_id: params[:id], partida_id: params[:partida_id], detalle_id: detalle_id, actor: current_user)
    end
    render json: { data: data, msg: ['Match bancario registrado.'] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def unmatch
    data = servicio.desvincular!(conciliacion_id: params[:id], partida_id: params[:partida_id], actor: current_user)
    render json: { data: data, msg: ['Match desvinculado; el historial se conserva.'] }, status: :ok
  rescue Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def close
    data = servicio.cerrar!(id: params[:id], actor: current_user, tasa_cierre: params[:tasa_cierre])
    render json: { data: data, msg: ['Conciliación bancaria cerrada y balanceada.'] }, status: :ok
  rescue Contabilidad::ConciliacionBancaria::ErrorOperacion, PeriodoFiscal::PeriodoCerradoError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def cancel
    motivo = params.require(:motivo)
    data = servicio.cancelar!(id: params[:id], actor: current_user, motivo: motivo)
    render json: { data: data, msg: ['Conciliación bancaria cancelada; su historial se conserva.'] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::ConciliacionBancaria::ErrorOperacion, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
    render_error(error)
  end

  private

  def authorize_action!
    accion = {
      'index' => 'read_all', 'show' => 'read_one', 'candidatos' => 'read_candidates', 'create' => 'create',
      'partidas' => 'add_line', 'importar_partidas' => 'add_line', 'transitos' => 'read_one', 'registrar_transito' => 'add_line',
      'cargos_candidatos' => 'read_candidates', 'identificar_cargo' => 'identificar_cargo',
      'match' => 'match', 'unmatch' => 'unmatch', 'close' => 'close', 'cancel' => 'cancel'
    }.fetch(action_name)

    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'conciliacion_bancaria' }, acciones: { descripcion: accion }).exists?
    if autorizado && action_name == 'identificar_cargo'
      autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'conciliacion_bancaria' }, acciones: { descripcion: 'match' }).exists?
    end
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para administrar conciliaciones bancarias.'] }, status: :forbidden
  end

  def parametros_conciliacion
    params.require(:conciliacion_bancaria).permit(:cuenta_bancaria_id, :fecha_desde, :fecha_hasta,
      :saldo_inicial_extracto, :saldo_final_extracto, :tasa_apertura, :tasa_cierre).to_h.symbolize_keys
  end

  def parametros_partida
    params.require(:partida_extracto_bancario).permit(:fecha, :referencia, :descripcion, :monto).to_h.symbolize_keys
  end

  def servicio
    @servicio ||= Contabilidad::ConciliacionBancaria.new
  end

  def render_error(error)
    status = error.is_a?(ActiveRecord::RecordNotFound) ? :not_found : :unprocessable_entity
    mensajes = if error.is_a?(ActiveRecord::RecordInvalid)
      error.record.errors.full_messages
    elsif error.is_a?(ActiveRecord::RecordNotUnique)
      ['El recurso ya fue conciliado por otra operación. Actualice la vista e inténtelo de nuevo.']
    else
      [error.message]
    end
    render json: { data: nil, msg: mensajes }, status: status
  end
end
