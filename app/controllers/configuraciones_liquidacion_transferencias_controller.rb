class ConfiguracionesLiquidacionTransferenciasController < ApplicationController
  before_action :authorize_action!

  def show
    fecha = params[:fecha].presence || Date.current.iso8601
    data = ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      Contabilidad::ConfiguracionLiquidacionTransferencia.new.consultar(fecha: fecha)
    end
    render json: { data: data, msg: [] }, status: :ok
  rescue Contabilidad::ConfiguracionLiquidacionTransferencia::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def create
    config = Contabilidad::ConfiguracionLiquidacionTransferencia.new.publicar!(
      atributos: parametros_configuracion.to_h.symbolize_keys,
      actor: current_user
    )
    render json: {
      data: Contabilidad::ConfiguracionLiquidacionTransferencia.new.consultar(fecha: config.vigente_desde.iso8601),
      msg: ['La versión de configuración de liquidación de transferencias fue publicada.']
    }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::ConfiguracionLiquidacionTransferencia::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => error
    render json: { data: nil, msg: error.record.errors.full_messages }, status: :unprocessable_entity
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
      .where(permisos: { descripcion: 'configuracion_liquidacion_transferencia' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para consultar o publicar la configuración de liquidaciones de transferencias.'] }, status: :forbidden
  end

  def parametros_configuracion
    params.require(:configuracion_liquidacion_transferencia).permit(
      :vigente_desde, :motivo, :cuenta_contable_transito_id, :politica_fecha_reversa
    )
  end
end
