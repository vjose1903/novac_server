class ConfiguracionesFlujosEfectivosController < ApplicationController
  before_action :authorize_action!

  def show
    data = lectura_consistente do
      servicio.consultar(fecha: params[:fecha].presence || Date.current.iso8601)
    end
    render json: { data: data, msg: [] }, status: :ok
  rescue Contabilidad::ConfiguracionFlujoEfectivo::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def create
    configuracion = servicio.publicar!(atributos: parametros_configuracion.to_h.symbolize_keys, actor: current_user)
    render json: {
      data: servicio.consultar(fecha: configuracion.vigente_desde.iso8601),
      msg: ['La versión de configuración de efectivo y equivalentes fue publicada.']
    }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::ConfiguracionFlujoEfectivo::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => error
    render json: { data: nil, msg: error.record.errors.full_messages }, status: :unprocessable_entity
  end

  def diagnostico
    data = lectura_consistente do
      servicio.diagnosticar(desde: params[:desde], hasta: params[:hasta])
    end
    render json: {
      data: data,
      msg: []
    }, status: :ok
  rescue Contabilidad::ConfiguracionFlujoEfectivo::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def authorize_action!
    accion = action_name == 'create' ? 'create' : 'read_one'
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'configuracion_flujo_efectivo' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para consultar o publicar la configuración de efectivo y equivalentes.'] }, status: :forbidden
  end

  def parametros_configuracion
    params.require(:configuracion_flujo_efectivo).permit(
      :vigente_desde, :motivo, :metodo,
      cuentas: %i[cuenta_contable_id clasificacion restringida],
      politicas: %i[politica opcion etiqueta cuenta_contable_id],
      reglas: %i[selector_tipo fuente evento rol plantilla_key plantilla_version cuenta_contable_id actividad rubro orden ajuste_indirecto]
    )
  end

  def servicio
    @servicio ||= Contabilidad::ConfiguracionFlujoEfectivo.new
  end

  def lectura_consistente(&block)
    ActiveRecord::Base.transaction(isolation: :repeatable_read, &block)
  end
end
