class AjustesInventarioController < ApplicationController
  before_action :authorize_action!
  before_action :set_ajuste, only: %i[approve reverse]

  def index
    render json: { data: servicio.listar(q: params[:q], page: params[:page]), msg: [] }, status: :ok
  end

  def create
    ajuste = servicio.crear!(atributos: parametros, actor: current_user)
    render json: { data: ajuste.id, msg: ['Borrador de ajuste guardado.'] }, status: :created
  rescue ActionController::ParameterMissing, Inventario::AjustesInventario::Error => error
    render_error(error)
  end

  def approve
    key = params.require(:ajuste_inventario).permit(:request_key)[:request_key]
    servicio.aprobar!(ajuste: @ajuste, request_key: key, actor: current_user)
    render json: { data: @ajuste.id, msg: ['Ajuste aprobado y contabilizado.'] }, status: :ok
  rescue ActionController::ParameterMissing, Inventario::AjustesInventario::Error => error
    render_error(error)
  end

  def reverse
    servicio.revertir!(ajuste: @ajuste, atributos: parametros_reversion, actor: current_user)
    render json: { data: @ajuste.id, msg: ['Ajuste revertido con movimientos compensatorios.'] }, status: :ok
  rescue ActionController::ParameterMissing, Inventario::AjustesInventario::Error => error
    render_error(error)
  end

  private

  def authorize_action!
    accion = { 'index' => 'read_one', 'create' => 'create', 'approve' => 'approve', 'reverse' => 'reverse' }.fetch(action_name)
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'ajuste_inventario' }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para administrar ajustes de inventario.'] }, status: :forbidden unless autorizado
  end

  def set_ajuste
    @ajuste = AjusteInventario.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { data: nil, msg: ['No se encontró el ajuste de inventario.'] }, status: :not_found
  end

  def parametros
    params.require(:ajuste_inventario).permit(:articulo_id, :clase_ajuste, :fecha_efectiva,
      :cantidad_indicada, :costo_entrada, :motivo, :request_key).to_h.symbolize_keys
  end

  def parametros_reversion
    params.require(:reversion_ajuste_inventario).permit(:fecha_efectiva, :motivo, :request_key).to_h.symbolize_keys
  end

  def servicio
    @servicio ||= Inventario::AjustesInventario.new
  end

  def render_error(error)
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end
end
