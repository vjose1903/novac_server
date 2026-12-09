class RecibosIngresosController < ApplicationController
  before_action :autorizar_cobro!, only: [:create, :update, :destroy, :revertirRecibos]
  before_action :set_recibos_ingreso, only: [:show, :update, :destroy]


  # GET /recibos_ingresos
  def index
    return Response.new(params, nil, RecibosIngreso.where({estado: true}).order('id DESC'), nil, get_parametros_opcionales).send_response self
  end

  # GET /recibos_ingresos/1
  def show
    return Response.new(params, nil, @recibos_ingreso, nil, get_parametros_opcionales.merge({ all: true }), RecibosIngreso.models_includes).send_response self
  end


  def getRecibosFiltrados
    arg = params["arg"]
    resultado = RecibosIngreso.filtrarRecibos(arg, set_paginate_options(params))
    resultado.send_response self
  end


  def crear_actualizar_recibo
		parametros = params
		parametros["id"] = params["id"] if params["id"]
    # Empresa de la solicitud (misma cabecera que usa el modulo de viajes); se valida contra la instalacion en MoraConfiguracion.
    parametros["empresa_id"] = request.headers['X-Empresa-Id'].presence || params['empresa_id']

    resultado = RecibosIngreso.create_update_recibo(parametros, true)
		resultado.send_response self
	end

  # POST /recibos_ingresos
  def create
    crear_actualizar_recibo
  end

  # PATCH/PUT /recibos_ingresos/1
  def update
    crear_actualizar_recibo
  end

  def revertirRecibos
    resultado = RecibosIngreso.revertirRecibo(params)
    resultado.send_response self
  end


  # DELETE /recibos_ingresos/1
  # Un recibo con detalles tiene efecto financiero (balances de facturas y cliente): borrarlo sin revertir dejaria los saldos
  # inconsistentes. Se rechaza con 409 y se indica la anulacion (revertir), que si restaura los saldos bajo lock.
  def destroy
    if @recibos_ingreso.detalle_recibos.exists?
      resultado = Response.new
      resultado.add_msg('El recibo tiene efecto financiero y no se puede borrar: anúlelo para revertir los balances.')
      resultado.set_status(HTTP_STATUS_CODE[:conflict])
      return resultado.send_response self
    end

    resultado = borrar_entidad(@recibos_ingreso)
    resultado.send_response self
  end

  private

  # Un permiso por accion, como en el resto del sistema (seedConstantes: permiso `recibo_ingreso` + accion create/update).
  # POST => recibo_ingreso_create, PUT/PATCH => recibo_ingreso_update. No existe un permiso especifico para mora personalizada
  # y no se inventa uno: quien puede cobrar puede usarla.
  # destroy => recibo_ingreso_destroy y revertirRecibos (anulacion) => recibo_ingreso_revertir_recibo (acciones definidas en seedConstantes).
  PERMISO_POR_ACCION = {
    'create' => 'recibo_ingreso_create', 'update' => 'recibo_ingreso_update', 'destroy' => 'recibo_ingreso_destroy',
    'revertirRecibos' => 'recibo_ingreso_revertir_recibo'
  }.freeze

  # Mensaje por accion (el permiso exigido no cambia). Formato estandar de errores del API: { data: nil, msg: [..] } (lista), que el
  # interceptor del FE muestra como notificacion; un string en msg no se mostraba y el usuario veia un 403 silencioso.
  MENSAJE_SIN_PERMISO = {
    'create' => 'No tienes permiso para registrar recibos.',
    'update' => 'No tienes permiso para modificar recibos.',
    'destroy' => 'No tienes permiso para eliminar recibos.',
    'revertirRecibos' => 'No tienes permiso para anular recibos.'
  }.freeze

  def autorizar_cobro!
    usuario = current_user
    return if usuario && usuario.get_permisos.map { |registro| registro['permiso'] }.include?(PERMISO_POR_ACCION.fetch(action_name))

    render json: { data: nil, msg: [MENSAJE_SIN_PERMISO.fetch(action_name)] }, status: HTTP_STATUS_CODE[:forbidden]
  end

  def get_parametros_opcionales
    return {
      all:                validate_optional_param(params, 'all') ?               params['all'].to_boolean :               false,
      user_id:            validate_optional_param(params, 'user_id') ?           params['user_id'].to_boolean :           false,
      cliente_id:         validate_optional_param(params, 'cliente_id') ?        params['cliente_id'].to_boolean :        false,
      total:              validate_optional_param(params, 'total') ?             params['total'].to_boolean :             false,
      forma_pago:         validate_optional_param(params, 'forma_pago') ?        params['forma_pago'].to_boolean :        false,
      metodos_de_pago:    validate_optional_param(params, 'metodos_de_pago') ?   params['metodos_de_pago'].to_boolean :   false,
      tipo_factura_id:    validate_optional_param(params, 'tipo_factura_id') ?   params['tipo_factura_id'].to_boolean :   false,
      devuelta:           validate_optional_param(params, 'devuelta') ?          params['devuelta'].to_boolean :          false,
      fecha_equivalente:  validate_optional_param(params, 'fecha_equivalente') ? params['fecha_equivalente'].to_boolean : false,
      estado:             validate_optional_param(params, 'estado') ?            params['estado'].to_boolean :            false,
      incidencias:        validate_optional_param(params, 'incidencias') ?       params['incidencias'].to_boolean :       false,
      numero_recibo:      validate_optional_param(params, 'numero_recibo') ?     params['numero_recibo'].to_boolean :     false,
      cliente:            validate_optional_param(params, 'cliente') ?           params['cliente'].to_boolean :           false,
      user:               validate_optional_param(params, 'user') ?              params['user'].to_boolean :              false,
      detalle_recibos:    validate_optional_param(params, 'detalle_recibos') ?   params['detalle_recibos'].to_boolean :   false,
    }
  end

  # Use callbacks to share common setup or constraints between actions.
  def set_recibos_ingreso
    respuesta = set_entidad(RecibosIngreso, params)
    @recibos_ingreso = respuesta.get_data
    return respuesta.send_response self if @recibos_ingreso.nil?
  end
end
