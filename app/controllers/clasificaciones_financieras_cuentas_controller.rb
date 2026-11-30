class ClasificacionesFinancierasCuentasController < ApplicationController
  before_action :authorize_action!

  def index
    render json: {
      data: servicio.consultar(fecha: params[:fecha].presence || Date.current.iso8601),
      msg: []
    }, status: :ok
  rescue Contabilidad::ClasificacionesFinancierasCuentas::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def update
    clasificacion = servicio.guardar!(atributos: parametros_clasificacion.to_h.symbolize_keys, actor: current_user)
    render json: {
      data: servicio.consultar(fecha: params[:fecha_consulta].presence || clasificacion.vigente_desde.iso8601),
      msg: ['Clasificación financiera registrada correctamente.']
    }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::ClasificacionesFinancierasCuentas::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => error
    render json: { data: nil, msg: error.record.errors.full_messages }, status: :unprocessable_entity
  end

  private

  def authorize_action!
    accion = action_name == 'index' ? 'read_all' : 'update'
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'clasificacion_financiera_cuenta' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para administrar las clasificaciones financieras de cuentas.'] }, status: :forbidden
  end

  def parametros_clasificacion
    params.require(:clasificacion_financiera_cuenta).permit(
      :cuenta_contable_id, :vigente_desde, :estado_resultados_categoria,
      :balance_categoria, :motivo, :confirmar_reinterpretacion_historica
    )
  end

  def servicio
    @servicio ||= Contabilidad::ClasificacionesFinancierasCuentas.new
  end
end
