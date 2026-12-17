class ConfiguracionesRevaluacionAuxiliaresFxController < ApplicationController
  include RevaluacionAuxiliarFxApi
  PERMISO = 'configuracion_revaluacion_auxiliar_fx'.freeze
  ACCIONES = { 'index' => 'read_all', 'create' => 'create' }.freeze

  def index
    render json: { data: ConfiguracionRevaluacionAuxiliarFx.order(version: :desc), msg: [] }
  end

  def create
    p = params.require(:configuracion_revaluacion_auxiliar_fx)
      .permit(:vigente_desde, :fuente_tasa, :politica_reversa, :cuenta_ganancia_id, :cuenta_perdida_id)
    data = revaluacion_fx.configurar!(atributos: p.to_h.symbolize_keys, actor: current_user)
    render json: { data: data, msg: ['Configuración registrada.'] }, status: :created
  end
end
