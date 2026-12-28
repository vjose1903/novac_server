class ConfiguracionesReemplazoFiscalElectronicoController < ApplicationController
  include FiscalApi
  PERMISO = 'configuracion_reemplazo_fiscal_electronico'.freeze
  ACCIONES = { 'index' => 'read_all', 'create' => 'create' }.freeze

  def index
    render json: { data: ConfiguracionReemplazoFiscal.order(version: :desc), msg: [] }
  end

  def create
    p = params.require(:configuracion_reemplazo_fiscal_electronico).permit(:vigente_desde, :tratamiento, :motivo)
    data = Contabilidad::ReemplazoFiscalElectronico.configurar!(atributos: p.to_h.symbolize_keys, actor: current_user)
    render json: { data: data, msg: ['Política registrada.'] }, status: :created
  end

  private

  def render_fiscal_error(error)
    super
  end
end
