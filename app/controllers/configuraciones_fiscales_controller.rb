class ConfiguracionesFiscalesController < ApplicationController
  include FiscalApi
  PERMISO = 'configuracion_fiscal'.freeze
  ACCIONES = { 'index' => 'read_all', 'create' => 'create' }.freeze

  def index
    render json: { data: ConfiguracionFiscal.order(version: :desc), msg: [] }
  end

  def create
    p = params.require(:configuracion_fiscal).permit(:vigente_desde, :rnc, :regimen, :modo_emisor,
      :usa_itbis, :presenta_606, :presenta_607, cuentas: ConfiguracionFiscal::ROLES.map(&:to_sym))
    data = registro_fiscal.configurar!(atributos: p.to_h.symbolize_keys, actor: current_user)
    render json: { data: data, msg: ['Configuración fiscal registrada.'] }, status: :created
  end
end
