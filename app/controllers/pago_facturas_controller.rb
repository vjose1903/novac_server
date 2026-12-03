class PagoFacturasController < ApplicationController
  before_action :authorize_contable_payment!, only: [:create]
  before_action :set_pago_factura, only: [:show, :destroy]


  # GET /pago_facturas
  def index
    return Response.new(params, nil, PagoFactura.where({estado: true}).order('id DESC'), nil, { all: true }).send_response self
  end

  # GET /pago_facturas/1
  def show
    return Response.new(params, nil, @pago_factura, nil, { all: true }).send_response self
  end

  def getPagosFiltrados
    arg = params["arg"]
    resultado = PagoFactura.filtrarPagos(arg, parse_pagination_params(params))
    resultado.send_response self
  end

  def crear_actualizar_pago
    parametros = params
    parametros["id"] = params["id"] if params["id"]

    resultado = PagoFactura.create_update(parametros, true)
    resultado.send_response self
  end

  # POST /pago_facturas
  def create
    resultado = if system_has_contabilidad == true
      Contabilidad::PagoSuplidorConCheque.crear(params)
    else
      PagoFactura.create_update(params, true)
    end
    resultado.send_response self
  end

  # PATCH/PUT /pago_facturas/1
  def update
    crear_actualizar_pago
  end

	def revertirPagos
    resultado = PagoFactura.revertirPago(params)
    resultado.send_response self
  end

  # DELETE /pago_facturas/1
  def destroy
    resultado = borrar_entidad(@pago_factura)
    resultado.send_response self
  end

  private
    def authorize_contable_payment!
      return if system_has_contabilidad != true
      unless current_user
        render json: { data: nil, msg: ['Para registrar un pago contable debe iniciar sesión.'] }, status: :unauthorized
        return
      end
      autorizado = current_user.roles_permisos_acciones
        .joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'pagos_compras' }, acciones: { descripcion: 'create' })
        .exists?
      return if autorizado

      render json: { data: nil, msg: ['No tiene permiso para registrar pagos de compras.'] }, status: :forbidden
    end

    # Use callbacks to share common setup or constraints between actions.
    def set_pago_factura
      respuesta = set_entidad(PagoFactura, params)
      @pago_factura = respuesta.get_data
      return respuesta.send_response self if @pago_factura.nil?
    end
end
