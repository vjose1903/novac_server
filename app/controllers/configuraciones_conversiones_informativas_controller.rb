class ConfiguracionesConversionesInformativasController < ApplicationController
  include FiscalApi
  PERMISO = 'configuracion_conversion_informativa'.freeze
  ACCIONES = { 'index' => 'read_all', 'create' => 'create' }.freeze

  def index
    render json: { data: ConfiguracionConversionInformativa.order(version: :desc), msg: [] }
  end

  def create
    p = params.require(:configuracion_conversion_informativa).permit(:vigente_desde, :tratamiento, :motivo)
    data = Contabilidad::ConversionInformativa.configurar!(atributos: p.to_h.symbolize_keys, actor: current_user)
    render json: { data: data, msg: ['Configuración registrada.'] }, status: :created
  rescue Contabilidad::ConversionInformativa::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end
end
