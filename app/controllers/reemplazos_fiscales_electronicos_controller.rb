class ReemplazosFiscalesElectronicosController < ApplicationController
  include FiscalApi
  PERMISO = 'reemplazo_fiscal_electronico'.freeze
  ACCIONES = { 'index' => 'read_all', 'reconsultar' => 'create' }.freeze

  def index
    scope = ReemplazoFiscalElectronico.where(estado: 'pendiente')
    data = scope.order(:id).limit(100).includes(:factura_origen, :factura_fiscal).map do |r|
      { id: r.id, factura_origen_id: r.factura_origen_id, factura_fiscal_id: r.factura_fiscal_id,
        ncf_origen: r.factura_origen.numero_comprobante, ncf_fiscal: r.factura_fiscal.numero_comprobante,
        numero_comprobante: r.factura_fiscal.numero_comprobante, fecha_contable: r.fecha_contable,
        estado: r.estado, fiscal_status: r.factura_fiscal.dgii_fiscal_status, ultimo_error: r.ultimo_error }
    end
    render json: { data: data, msg: [], total_registros: scope.count }
  end

  def reconsultar
    r = Contabilidad::ReemplazoFiscalElectronico.reconsultar!(id: params[:id], clave: params[:clave], motivo: params[:motivo], actor: current_user)
    render json: { data: { id: r.id, reemplazo_id: r.reemplazo_fiscal_electronico_id, estado: 'consulta_encolada' }, msg: ['Reconsulta encolada sin retransmisión.'] }
  end
end
