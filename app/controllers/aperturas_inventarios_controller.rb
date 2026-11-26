class AperturasInventariosController < ApplicationController
  before_action :authorize_action!

  def show
    render json: { data: servicio.mostrar, msg: [] }, status: :ok
  end

  def create
    servicio.crear!(atributos: parametros_apertura, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Borrador de apertura guardado.'] }, status: :created
  rescue ActionController::ParameterMissing, Inventario::Apertura::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def update
    servicio.actualizar!(apertura: apertura, atributos: parametros_apertura, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Borrador de apertura actualizado.'] }, status: :ok
  rescue ActionController::ParameterMissing, Inventario::Apertura::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  def approve
    request_key = params.require(:apertura_inventario).permit(:request_key)[:request_key]
    servicio.aprobar!(apertura: apertura, request_key: request_key, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Apertura de inventario aprobada correctamente.'] }, status: :ok
  rescue ActionController::ParameterMissing, Inventario::Apertura::Error, PeriodoFiscal::PeriodoCerradoError,
         ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
    render_error(error)
  end

  private

  def authorize_action!
    accion = {
      'show' => 'read_one',
      'create' => 'create',
      'update' => 'update',
      'approve' => 'approve'
    }.fetch(action_name)

    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'apertura_inventario' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para administrar la apertura del inventario.'] }, status: :forbidden
  end

  def apertura
    @apertura ||= AperturaInventario.find(params[:id])
  end

  def parametros_apertura
    params.require(:apertura_inventario).permit(
      :fecha_corte,
      :request_key,
      :recapturar_snapshot,
      detalles: %i[articulo_id cantidad_base costo_unitario_funcional existencia_snapshot articulo_updated_at_snapshot]
    ).to_h.symbolize_keys
  end

  def servicio
    @servicio ||= Inventario::Apertura.new
  end

  def render_error(error)
    mensajes = if error.is_a?(ActiveRecord::RecordInvalid)
      error.record.errors.full_messages
    else
      [error.message]
    end
    render json: { data: nil, msg: mensajes }, status: :unprocessable_entity
  end
end
