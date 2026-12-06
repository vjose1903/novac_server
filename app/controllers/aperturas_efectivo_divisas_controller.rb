class AperturasEfectivoDivisasController < ApplicationController
  before_action :authorize_action!
  rescue_from ActiveRecord::RecordNotFound, with: :render_not_found

  def show
    render json: { data: servicio.mostrar(periodo_fiscal_id: params[:periodo_fiscal_id]), msg: [] }, status: :ok
  rescue Contabilidad::AperturaEfectivoDivisa::ErrorOperacion => error
    render_error(error)
  end

  def candidatos
    render json: { data: servicio.candidatos(periodo_fiscal_id: params[:periodo_fiscal_id]), msg: [] }, status: :ok
  rescue Contabilidad::AperturaEfectivoDivisa::ErrorOperacion => error
    render_error(error)
  end

  def create
    apertura = servicio.crear!(atributos: parametros_apertura, actor: current_user)
    render json: { data: servicio.mostrar(periodo_fiscal_id: apertura.periodo_fiscal_id), msg: ['Borrador de posiciones iniciales guardado.'] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::AperturaEfectivoDivisa::ErrorOperacion,
         ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def update
    apertura = servicio.actualizar!(apertura: apertura_actual, atributos: parametros_apertura, actor: current_user)
    render json: { data: servicio.mostrar(periodo_fiscal_id: apertura.periodo_fiscal_id), msg: ['Borrador de posiciones iniciales actualizado.'] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::AperturaEfectivoDivisa::ErrorOperacion,
         ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def approve
    request_key = params.require(:apertura_efectivo_divisa).permit(:request_key)[:request_key]
    apertura = servicio.aprobar!(apertura: apertura_actual, request_key: request_key, actor: current_user)
    render json: { data: servicio.mostrar(periodo_fiscal_id: apertura.periodo_fiscal_id), msg: ['Posición inicial de efectivo en moneda extranjera aprobada.'] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::AperturaEfectivoDivisa::ErrorOperacion,
         ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def discard
    atributos = params.require(:apertura_efectivo_divisa).permit(:request_key, :motivo)
    apertura = servicio.descartar!(apertura: apertura_actual, request_key: atributos[:request_key],
      motivo: atributos[:motivo], actor: current_user)
    render json: { data: servicio.serializar_apertura(apertura), msg: ['Borrador de posición inicial descartado; el historial se conservó.'] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::AperturaEfectivoDivisa::ErrorOperacion,
         ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  private

  def authorize_action!
    accion = {
      'show' => 'read_one', 'candidatos' => 'read_candidates', 'create' => 'create',
      'update' => 'update', 'approve' => 'approve', 'discard' => 'discard'
    }.fetch(action_name)
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'apertura_efectivo_divisa' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado
    render json: { data: nil, msg: ['No tiene permiso para administrar la apertura de efectivo en moneda extranjera.'] }, status: :forbidden
  end

  def apertura_actual
    @apertura_actual ||= AperturaEfectivoDivisa.find(params[:id])
  end

  def parametros_apertura
    params.require(:apertura_efectivo_divisa).permit(
      :periodo_fiscal_id, :request_key,
      detalles: %i[detalle_asiento_contable_id divisa_id unidades tasa_aplicada fecha_tasa]
    ).to_h.symbolize_keys
  end

  def servicio
    @servicio ||= Contabilidad::AperturaEfectivoDivisa.new
  end

  def render_error(error)
    mensajes = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    render json: { data: nil, msg: mensajes }, status: :unprocessable_entity
  end

  def render_not_found(_error)
    render json: { data: nil, msg: ['No se encontró la posición inicial de efectivo en moneda extranjera.'] }, status: :not_found
  end
end
