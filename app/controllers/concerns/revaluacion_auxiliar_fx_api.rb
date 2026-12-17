module RevaluacionAuxiliarFxApi
  extend ActiveSupport::Concern

  included do
    before_action :authorize_revaluacion!
    rescue_from Contabilidad::RevaluacionAuxiliaresFx::Error, ActiveRecord::RecordInvalid,
      ActiveRecord::RecordNotUnique, ActiveRecord::RecordNotFound, ActionController::ParameterMissing,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia, with: :render_revaluacion_error
  end

  private

  def authorize_revaluacion!
    unless current_user
      render json: { data: nil, msg: ['Debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    accion = self.class::ACCIONES.fetch(action_name)
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: self.class::PERMISO }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para esta operación.'] }, status: :forbidden unless autorizado
  end

  def render_revaluacion_error(error)
    mensajes = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    render json: { data: nil, msg: mensajes }, status: error.is_a?(ActiveRecord::RecordNotFound) ? :not_found : :unprocessable_entity
  end

  def revaluacion_fx
    Contabilidad::RevaluacionAuxiliaresFx.new
  end
end
