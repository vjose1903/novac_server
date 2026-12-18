class PagoFacturasController < ApplicationController
  before_action :authorize_contable_payment!, only: %i[create create_fx create_local_mixto update crear_actualizar_pago revertir_fx revertir_apertura revertir_contable estado_fx estado_local_mixto]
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
    if system_has_contabilidad == true
      return render json: { data: nil, msg: ['Los pagos contables se corrigen mediante una reversa autorizada y un nuevo pago.'] }, status: :conflict
    end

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

  # POST /pago_facturas/fx
  def create_fx
    return render json: { data: nil, msg: ['El pago FX a suplidor requiere contabilidad activa.'] }, status: :conflict unless system_has_contabilidad == true

    resultado = Contabilidad::PagoSuplidorFx.crear(params)
    resultado.send_response self
  end

  def estado_local_mixto
    habilitado = system_has_contabilidad == true && PlantillaAsientoAutomatico.vigente(Contabilidad::PagoSuplidorLocalMixto::EVENTO, Date.current).count == 1
    render json: { data: habilitado, msg: [] }, status: :ok
  end

  def create_local_mixto
    return render json: { data: nil, msg: ['El pago mixto requiere contabilidad activa.'] }, status: :conflict unless system_has_contabilidad == true
    Contabilidad::PagoSuplidorLocalMixto.new(params).crear.send_response self
  end

  # GET /pago_facturas/fx/estado
  def estado_fx
    habilitado = system_has_contabilidad == true &&
      Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS
    render json: { data: habilitado, msg: [] }, status: :ok
  end

  # POST /pago_facturas/:id/revertir_fx
  def revertir_fx
    return render json: { data: nil, msg: ['La reversa de pago FX requiere contabilidad activa.'] }, status: :conflict unless system_has_contabilidad == true

    resultado = Contabilidad::PagoSuplidorFx.revertir(pago_id: params[:id], params: params)
    resultado.send_response self
  end

  def revertir_apertura
    return render json: { data: nil, msg: ['La reversa requiere contabilidad activa.'] }, status: :conflict unless system_has_contabilidad == true
    reversa = Contabilidad::ReversionPagoApertura.new.revertir!(pago_id: params[:id], fecha_efectiva: params[:fecha_efectiva],
      motivo: params[:motivo], request_key: params[:request_key], actor: current_user)
    render json: { data: { id: reversa.id }, msg: ['Pago de apertura revertido correctamente.'] }
  rescue Contabilidad::ReversionPagoApertura::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def revertir_contable
    return render json: { data: nil, msg: ['La reversa requiere contabilidad activa.'] }, status: :conflict unless system_has_contabilidad == true
    if PagoSuplidorLocalMixto.exists?(pago_factura_id: params[:id])
      reversa = Contabilidad::ReversionPagoSuplidorLocalMixto.new.revertir!(pago_id: params[:id], fecha_efectiva: params[:fecha_efectiva],
        motivo: params[:motivo], request_key: params[:request_key], actor: current_user)
      return render json: { data: { id: reversa.id }, msg: ['Pago revertido correctamente.'] }
    end
    reversa = Contabilidad::ReversionPagoContable.new.revertir!(pago_id: params[:id], fecha_efectiva: params[:fecha_efectiva],
      motivo: params[:motivo], request_key: params[:request_key], actor: current_user)
    render json: { data: { id: reversa.id }, msg: ['Pago revertido correctamente.'] }
  rescue Contabilidad::ReversionPagoContable::Error, Contabilidad::ReversionPagoSuplidorLocalMixto::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  # PATCH/PUT /pago_facturas/1
  def update
    crear_actualizar_pago
  end

	def revertirPagos
    if system_has_contabilidad == true
      return render json: { data: nil, msg: ['Los pagos contables se revierten mediante el flujo autorizado de compensación.'] }, status: :conflict
    end
    resultado = PagoFactura.revertirPago(params)
    resultado.send_response self
  end

  # DELETE /pago_facturas/1
  def destroy
    if system_has_contabilidad == true
      return render json: { data: nil, msg: ['Los pagos contables no se eliminan; utilice el flujo de reversa autorizado.'] }, status: :conflict
    end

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
      accion_requerida = %w[revertir_fx revertir_apertura revertir_contable].include?(action_name) ? 'revertir_pago' : 'create'
      autorizado = current_user.roles_permisos_acciones
        .joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'pagos_compras' }, acciones: { descripcion: accion_requerida })
        .exists?
      return if autorizado

      mensaje = accion_requerida == 'revertir_pago' ? 'No tiene permiso para revertir pagos de compras.' : 'No tiene permiso para registrar pagos de compras.'
      render json: { data: nil, msg: [mensaje] }, status: :forbidden
    end

    # Use callbacks to share common setup or constraints between actions.
    def set_pago_factura
      respuesta = set_entidad(PagoFactura, params)
      @pago_factura = respuesta.get_data
      return respuesta.send_response self if @pago_factura.nil?
    end
end
