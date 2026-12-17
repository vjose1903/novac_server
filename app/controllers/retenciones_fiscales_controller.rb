class RetencionesFiscalesController < ApplicationController
  include FiscalApi
  PERMISO = 'retencion_fiscal'.freeze
  ACCIONES = { 'index' => 'read_all', 'create' => 'create', 'revertir' => 'reverse' }.freeze

  def index
    scope = RetencionFiscal.order(id: :desc)
    scope = scope.where(evidencia_fiscal_id: params[:evidencia_fiscal_id]) if params[:evidencia_fiscal_id].present?
    render json: { data: scope.limit(500), msg: [] }
  end

  def create
    p = params.require(:retencion_fiscal).permit(:evidencia_fiscal_id, :detalle_asiento_contable_id, :tipo, :codigo_isr, :fecha, :monto)
    data = registro_fiscal.retener!(atributos: p.to_h.symbolize_keys, actor: current_user)
    render json: { data: data, msg: ['Retención vinculada al mayor.'] }, status: :created
  end

  def revertir
    p = params.require(:retencion_fiscal).permit(:detalle_asiento_contable_id, :fecha, :motivo)
    data = registro_fiscal.retener!(atributos: p.to_h.symbolize_keys, actor: current_user, reversa_de: params[:id])
    render json: { data: data, msg: ['Reversa fiscal registrada.'] }, status: :created
  end
end
