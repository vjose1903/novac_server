class DeclaracionesFiscalesController < ApplicationController
  include FiscalApi
  PERMISO = 'declaracion_fiscal'.freeze
  ACCIONES = { 'index' => 'read_all', 'show' => 'read_one', 'create' => 'create', 'exportar' => 'export' }.freeze

  def index
    scope = DeclaracionFiscal.order(id: :desc)
    scope = scope.where(periodo_fiscal_id: params[:periodo_fiscal_id]) if params[:periodo_fiscal_id].present?
    render json: { data: scope.limit(500).map { |d| resumen(d) }, msg: [] }
  end

  def show
    d = DeclaracionFiscal.find(params[:id])
    render json: { data: d.as_json.merge('vigente' => declaracion_fiscal.vigente?(d)), msg: [] }
  end

  def create
    p = params.require(:declaracion_fiscal).permit(:periodo_fiscal_id, :mes)
    d = declaracion_fiscal.crear!(periodo_fiscal_id: p[:periodo_fiscal_id], mes: p[:mes], actor: current_user)
    render json: { data: resumen(d), msg: ['Declaración fiscal guardada.'] }, status: :created
  end

  def exportar
    d = DeclaracionFiscal.find(params[:id])
    contenido, nombre = declaracion_fiscal.exportar!(declaracion: d, formato: params.require(:formato).to_s)
    send_data contenido, filename: nombre, type: 'text/plain; charset=utf-8', disposition: 'attachment'
  end

  private

  def resumen(d)
    d.as_json.except('snapshot').merge('vigente' => declaracion_fiscal.vigente?(d))
  end
end
