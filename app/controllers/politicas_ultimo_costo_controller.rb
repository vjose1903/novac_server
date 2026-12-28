class PoliticasUltimoCostoController < ApplicationController
  before_action :authorize_action!

  def show
    render json: { data: servicio.mostrar, msg: [] }, status: :ok
  end

  def create
    servicio.publicar!(atributos: parametros, actor: current_user)
    render json: { data: servicio.mostrar, msg: ['Política guardada. La salida al último costo continúa bloqueada.'] }, status: :created
  rescue Inventario::ConfiguracionUltimoCosto::Conflicto => error
    render json: { data: nil, msg: [error.message] }, status: :conflict
  rescue Inventario::ConfiguracionUltimoCosto::Error, ActionController::ParameterMissing, ActiveRecord::RecordInvalid => error
    mensajes = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    render json: { data: nil, msg: mensajes }, status: :unprocessable_entity
  end

  private

  def authorize_action!
    unless current_user
      render json: { data: nil, msg: ['Debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    accion = action_name == 'show' ? 'read_one' : 'update'
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'configuracion_inventario_costeo' }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para administrar esta política.'] }, status: :forbidden unless autorizado
  end

  def parametros
    parametros = params.require(:politica_ultimo_costo)
    permitidos = Inventario::ConfiguracionUltimoCosto::CAMPOS + [:expected_version]
    if (parametros.keys.map(&:to_sym) - permitidos).any?
      raise Inventario::ConfiguracionUltimoCosto::Error, 'La solicitud contiene campos desconocidos.'
    end
    parametros.permit(*permitidos).to_h.symbolize_keys
  end

  def servicio
    @servicio ||= Inventario::ConfiguracionUltimoCosto.new
  end
end
