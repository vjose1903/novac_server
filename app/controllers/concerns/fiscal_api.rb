module FiscalApi
  extend ActiveSupport::Concern

  included do
    before_action :authorize_fiscal!
    rescue_from Contabilidad::ReemplazoFiscalElectronico::Error, Contabilidad::Fiscal::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique,
      ActiveRecord::RecordNotFound, ActionController::ParameterMissing, with: :render_fiscal_error
  end

  private

  def authorize_fiscal!
    unless current_user
      render json: { data: nil, msg: ['Debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    accion = self.class::ACCIONES.fetch(action_name)
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: self.class::PERMISO }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para esta operación fiscal.'] }, status: :forbidden unless autorizado
  end

  def render_fiscal_error(error)
    mensajes = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    status = error.is_a?(ActiveRecord::RecordNotFound) ? :not_found : :unprocessable_entity
    render json: { data: nil, msg: mensajes }, status: status
  end

  def registro_fiscal
    @registro_fiscal ||= Contabilidad::Fiscal::Registro.new
  end

  def declaracion_fiscal
    @declaracion_fiscal ||= Contabilidad::Fiscal::Declaracion.new
  end
end
