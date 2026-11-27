class FacturasAplicadasController < ApplicationController
  before_action :set_factura_aplicada, only: [:show]

	def getCantidadDevuelto
    resultado = FacturaAplicada.get_cantidad_devueltos(params)
    resultado.send_response self
  end

  # GET /facturas_aplicadas
  def index
    @facturas_aplicadas = FacturaAplicada.all

    return Response.new(params, HTTP_STATUS_CODE[:ok], @facturas_aplicadas, nil, {all: true}, FacturaAplicada.models_includes).send_response self
  end

  # GET /facturas_aplicadas/1
  def show
    return Response.new(params, nil, @factura_aplicada, nil, {all: true}, FacturaAplicada.models_includes).send_response self
  end

  private
    # Use callbacks to share common setup or constraints between actions.
    def set_factura_aplicada
      @factura_aplicada = FacturaAplicada.find(params[:id])
    end

end
