class ConciliacionFiscalController < ApplicationController
  include FiscalApi
  PERMISO = 'conciliacion_fiscal'.freeze
  ACCIONES = { 'show' => 'read_one' }.freeze

  def show
    data = Contabilidad::Fiscal::Conciliacion.new.call(periodo_fiscal_id: params.require(:periodo_fiscal_id), mes: params.require(:mes))
    render json: { data: data, msg: [] }
  end
end
