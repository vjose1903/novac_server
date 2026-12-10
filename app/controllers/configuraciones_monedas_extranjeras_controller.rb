class ConfiguracionesMonedasExtranjerasController < ApplicationController
  before_action :authorize_action!

  def show
    data = servicio.consultar(fecha: params[:fecha].presence || Date.current.iso8601)
    render json: { data: data, msg: [] }, status: :ok
  rescue Contabilidad::ConfiguracionMonedaExtranjera::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def create
    configuracion = servicio.publicar!(atributos: parametros_configuracion.to_h.symbolize_keys, actor: current_user)
    render json: {
      data: servicio.consultar(fecha: configuracion.vigente_desde.iso8601),
      msg: ['La nueva versión de políticas FX fue publicada.']
    }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::ConfiguracionMonedaExtranjera::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => error
    render json: { data: nil, msg: error.record.errors.full_messages }, status: :unprocessable_entity
  end

  private

  def authorize_action!
    accion = action_name == 'show' ? 'read_one' : 'create'
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'configuracion_moneda_extranjera' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para consultar o publicar la configuración de moneda extranjera.'] }, status: :forbidden
  end

  def parametros_configuracion
    params.require(:configuracion_moneda_extranjera).permit(
      :vigente_desde, :motivo, :factura_venta_fuente_tasa,
      recibo_ingreso: %i[fuente_tasa cuenta_ganancia_realizada_id cuenta_perdida_realizada_id],
      pago_suplidor_fx: %i[fuente_tasa cuenta_ganancia_realizada_id cuenta_perdida_realizada_id],
      conciliacion_bancaria_fx: %i[fuente_tasa cuenta_ganancia_realizada_id cuenta_perdida_realizada_id tratamiento_apertura tratamiento_cierre politica_reversa]
    )
  end

  def servicio
    @servicio ||= Contabilidad::ConfiguracionMonedaExtranjera.new
  end
end
