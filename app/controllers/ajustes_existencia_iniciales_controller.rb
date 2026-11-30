class AjustesExistenciaInicialesController < ApplicationController
  before_action :authorize_action!
  before_action :set_ajuste, only: %i[update destroy approve reverse]

  def index
    render json: { data: servicio.mostrar, msg: [] }, status: :ok
  end

  def create
    servicio.crear!(atributos: parametros_ajuste, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Borrador de ajuste inicial guardado.'] }, status: :created
  rescue ActionController::ParameterMissing, Inventario::AjustesExistenciaIniciales::Error,
    ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def update
    servicio.actualizar!(ajuste: @ajuste, atributos: parametros_ajuste, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Borrador de ajuste inicial actualizado.'] }, status: :ok
  rescue ActionController::ParameterMissing, Inventario::AjustesExistenciaIniciales::Error,
    ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def approve
    key = params.require(:ajuste_existencia_inicial).permit(:request_key)[:request_key]
    servicio.aprobar!(ajuste: @ajuste, request_key: key, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Ajuste inicial aprobado, valorizado y contabilizado.'] }, status: :ok
  rescue ActionController::ParameterMissing, Inventario::AjustesExistenciaIniciales::Error,
    PeriodoFiscal::PeriodoCerradoError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def destroy
    servicio.eliminar_borrador!(ajuste: @ajuste, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Borrador de ajuste inicial cancelado.'] }, status: :ok
  rescue Inventario::AjustesExistenciaIniciales::Error, ActiveRecord::RecordNotDestroyed => error
    render_error(error)
  end

  def reverse
    servicio.revertir!(ajuste: @ajuste, atributos: parametros_reversion, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Ajuste inicial revertido con movimientos y asiento compensatorios.'] }, status: :ok
  rescue ActionController::ParameterMissing, Inventario::AjustesExistenciaIniciales::Error,
    ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  private

  def authorize_action!
    accion = { 'index' => 'read_one', 'create' => 'create', 'update' => 'update', 'destroy' => 'destroy', 'approve' => 'approve', 'reverse' => 'reverse' }.fetch(action_name)
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'ajuste_existencia_inicial' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para administrar los ajustes iniciales de inventario.'] }, status: :forbidden
  end

  def set_ajuste
    @ajuste = AjusteExistenciaInicial.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { data: nil, msg: ['No se encontró el ajuste inicial de inventario.'] }, status: :not_found
  end

  def parametros_ajuste
    params.require(:ajuste_existencia_inicial).permit(
      :articulo_id, :fecha_efectiva, :cantidad_base, :costo_unitario_funcional, :motivo, :request_key
    ).to_h.symbolize_keys
  end

  def parametros_reversion
    params.require(:reversion_ajuste_existencia_inicial).permit(:fecha_efectiva, :motivo, :request_key).to_h.symbolize_keys
  end

  def servicio
    @servicio ||= Inventario::AjustesExistenciaIniciales.new
  end

  def render_error(error)
    messages = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    render json: { data: nil, msg: messages }, status: :unprocessable_entity
  end
end
