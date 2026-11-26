class ConfiguracionesCierresAnualesController < ApplicationController
  before_action :authorize_action!

  def show
    configuracion = ConfiguracionCierreAnual.includes(:cuentas_nominales).find_by(singleton_key: 'principal')
    service = servicio
    diagnosticos = service.diagnosticos(configuracion)
    render json: {
      data: {
        configuracion: service.serializar(configuracion),
        configurada: configuracion.present? && diagnosticos.empty?,
        diagnosticos: diagnosticos,
        opciones: service.opciones
      },
      msg: []
    }, status: :ok
  end

  def update
    configuracion = servicio.guardar!(atributos: parametros_configuracion.to_h.symbolize_keys, actor: current_user)
    diagnosticos = servicio.diagnosticos(configuracion)
    render json: {
      data: {
        configuracion: servicio.serializar(configuracion),
        configurada: diagnosticos.empty?,
        diagnosticos: diagnosticos,
        opciones: servicio.opciones
      },
      msg: ['Configuración de cierre anual guardada correctamente.']
    }, status: :ok
  rescue ActionController::ParameterMissing, ArgumentError, ActiveRecord::RecordInvalid => error
    mensajes = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    render json: { data: nil, msg: mensajes }, status: :unprocessable_entity
  end

  private

  def authorize_action!
    accion = action_name == 'show' ? 'read_one' : 'update'
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'configuracion_cierre_anual' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para administrar la configuración del cierre anual.'] }, status: :forbidden
  end

  def parametros_configuracion
    params.require(:configuracion_cierre_anual).permit(
      :cuenta_puente_id, :cuenta_acumulacion_id, :alcance_cuentas_nominales,
      :fecha_reverso, :tratamiento_dimensiones, :nominal_inactiva,
      cuentas_nominales_ids: []
    )
  end

  def servicio
    @servicio ||= Contabilidad::ConfiguracionCierreAnual.new
  end
end
