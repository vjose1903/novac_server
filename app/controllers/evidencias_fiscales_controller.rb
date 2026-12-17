class EvidenciasFiscalesController < ApplicationController
  include FiscalApi
  PERMISO = 'evidencia_fiscal'.freeze
  ACCIONES = { 'index' => 'read_all', 'create' => 'create' }.freeze

  def index
    scope = EvidenciaFiscal.order(id: :desc)
    scope = scope.where(documento_type: params[:documento_type], documento_id: params[:documento_id]) if params[:documento_type].present? && params[:documento_id].present?
    render json: { data: scope.limit(500), msg: [] }
  end

  def create
    campos = (Contabilidad::Fiscal::Registro::CAMPOS_606 + Contabilidad::Fiscal::Registro::CAMPOS_607 +
      %w[id_fiscal tipo_id ncf_modificado fecha_pago tasa_banco_central fecha_tasa_banco_central]).uniq.map(&:to_sym)
    p = params.require(:evidencia_fiscal).permit(:documento_type, :documento_id, :formato, :motivo_exclusion,
      detalle_itbis_ids: [], datos: campos)
    data = registro_fiscal.registrar!(atributos: p.to_h.symbolize_keys, actor: current_user)
    render json: { data: data, msg: ['Evidencia fiscal registrada.'] }, status: :created
  end
end
