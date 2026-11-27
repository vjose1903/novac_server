class DetalleFacturasController < ApplicationController
  before_action :set_detalle_factura, only: [:show]

  # GET /detalle_facturas
  def index
    @detalle_facturas = DetalleFactura.all

    render body: DetalleFacturaSerializer.collection_to_hash(@detalle_facturas).to_json, content_type: 'application/json'
  end

  # GET /detalle_facturas/1
  def show
    render body: DetalleFacturaSerializer.to_hash(@detalle_factura).to_json, content_type: 'application/json'
  end

  private

  # Use callbacks to share common setup or constraints between actions.
  def set_detalle_factura
    @detalle_factura = DetalleFactura.find(params[:id])
  end

end
