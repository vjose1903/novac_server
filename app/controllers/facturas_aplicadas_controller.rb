class FacturasAplicadasController < ApplicationController
  before_action :set_factura_aplicada, only: [:show]

	def getCantidadDevuelto
    user = get_current_user
    unless user
      return render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
    end

    autorizado = user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(
        permisos: { descripcion: 'facturas_aplicadas' },
        acciones: { descripcion: 'get_cantidad_devuelto' }
      )
      .exists?
    unless autorizado
      return render json: { data: nil, msg: ['No tiene permiso para consultar las cantidades devueltas.'] }, status: :forbidden
    end

    resultado = FacturaAplicada.get_cantidad_devueltos(params)
    resultado.send_response self
  end

  def getDespachosDisponibles
    user = get_current_user
    unless user
      return render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
    end

    autorizado = user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(
        permisos: { descripcion: 'facturas_aplicadas' },
        acciones: { descripcion: 'get_cantidad_devuelto' }
      )
      .exists?
    unless autorizado
      return render json: { data: nil, msg: ['No tiene permiso para consultar los despachos de devoluciones.'] }, status: :forbidden
    end

    AsignacionDespachoNotaCredito
      .despachos_disponibles_para_detalle_factura(params[:detalle_factura_id])
      .send_response self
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
