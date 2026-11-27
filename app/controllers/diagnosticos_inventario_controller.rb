class DiagnosticosInventarioController < ApplicationController
  before_action :authorize_read!

  def conciliacion
    extras = request.query_parameters.keys.map(&:to_s) - %w[articulo_id page per_page q]
    if extras.any?
      return render json: { data: nil, msg: ["Parámetros de consulta desconocidos: #{extras.join(', ')}."] }, status: :bad_request
    end

    data = servicio.listar(
      articulo_id: params[:articulo_id],
      page: params[:page],
      per_page: params[:per_page],
      q: params[:q]
    )
    render json: { data: data, msg: [] }, status: :ok
  rescue Inventario::DiagnosticoConciliacion::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def authorize_read!
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'diagnostico_conciliacion_inventario' }, acciones: { descripcion: 'read_all' })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para consultar el diagnóstico de conciliación de inventario.'] }, status: :forbidden
  end

  def servicio
    @servicio ||= Inventario::DiagnosticoConciliacion.new
  end
end
