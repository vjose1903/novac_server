class ConfiguracionesLiquidacionesDepositosController < ApplicationController
  before_action :authorize_action!

  def show
    data = ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      Contabilidad::ConfiguracionLiquidacionDeposito.new.consultar(fecha: params[:fecha].presence || Date.current.iso8601)
    end
    render json: { data: data, msg: [] }, status: :ok
  rescue Contabilidad::ConfiguracionLiquidacionDeposito::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def create
    config = Contabilidad::ConfiguracionLiquidacionDeposito.new.publicar!(atributos: parametros_configuracion.to_h.symbolize_keys, actor: current_user)
    render json: {
      data: Contabilidad::ConfiguracionLiquidacionDeposito.new.consultar(fecha: config.vigente_desde.iso8601),
      msg: ['La configuración de liquidación de depósitos fue publicada.']
    }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::ConfiguracionLiquidacionDeposito::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def authorize_action!
    accion = action_name == 'create' ? 'create' : 'read_one'
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'configuracion_liquidacion_deposito' }, acciones: { descripcion: accion }).exists?
    return if autorizado
    render json: { data: nil, msg: ['No tiene permiso para consultar o publicar la configuración de liquidación de depósitos.'] }, status: :forbidden
  end

  def parametros_configuracion
    params.require(:configuracion_liquidacion_deposito).permit(
      :vigente_desde, :motivo, :politica_fecha_reversa,
      origenes: %i[tipo_origen habilitado modo_contrapartida cuenta_contable_id fuente_tasa_fx
        tratamiento_valor_origen_fx cuenta_ganancia_realizada_fx_id cuenta_perdida_realizada_fx_id]
    )
  end
end
