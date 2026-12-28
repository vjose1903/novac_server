class RecibosIngresosController < ApplicationController
  before_action :autorizar_cobro!, only: [:create, :update, :destroy, :revertirRecibos]
  before_action :set_recibos_ingreso, only: [:show, :update, :destroy]

  def cheques_recibidos_capacidad
    return render(json: { data: nil, msg: ['Inicie sesión.'] }, status: :unauthorized) unless current_user
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'recibo_ingreso' }, acciones: { descripcion: %w[create read_one] }).exists?
    return render(json: { data: nil, msg: ['Permiso insuficiente.'] }, status: :forbidden) unless autorizado
    render json: { data: { capacidad_operativa: ConfiguracionChequesRecibidos.habilitada? && system_has_contabilidad == true }, msg: [] }
  end

  def cheques_recibidos
    return render(json: { data: nil, msg: ['Inicie sesión.'] }, status: :unauthorized) unless current_user
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'recibo_ingreso' }, acciones: { descripcion: 'read_one' }).exists?
    return render(json: { data: nil, msg: ['Permiso insuficiente.'] }, status: :forbidden) unless autorizado
    recibo = RecibosIngreso.find_by(id: params[:id])
    return render(json: { data: nil, msg: ['Recibo no encontrado.'] }, status: :not_found) unless recibo
    render json: { data: { capacidad_operativa: ConfiguracionChequesRecibidos.habilitada?,
      cheques: recibo.cheques_recibidos.order(:id).map { |c| Contabilidad::ChequesRecibidos.serializar(c) } }, msg: [] }
  end


  # GET /recibos_ingresos
  def index
    return Response.new(params, nil, RecibosIngreso.where({estado: true}).order('id DESC'), nil, get_parametros_opcionales, RecibosIngreso.models_includes).send_response self
  end

  # GET /recibos_ingresos/1
  def show
    return Response.new(params, nil, @recibos_ingreso, nil, get_parametros_opcionales.merge({ all: true }), RecibosIngreso.models_includes).send_response self
  end


  def getRecibosFiltrados
    arg = params["arg"]
    resultado = RecibosIngreso.filtrarRecibos(arg, parse_pagination_params(params))
    resultado.send_response self
  end

  def preview_asiento
    unless current_user
      return render json: { data: nil, msg: ['Para previsualizar el asiento debe iniciar sesión.'] }, status: :unauthorized
    end
    unless tiene_permiso_recibo_ingreso?('create') && tiene_permiso_asiento_automatico?('preview')
      return render json: { data: nil, msg: ['No tiene permiso para crear recibos y previsualizar asientos contables.'] }, status: :forbidden
    end

    if params[:opciones_fx].to_s == 'true'
      fecha_efectiva = RecibosIngreso.fecha_efectiva_para(params)
      fecha = fecha_efectiva.to_date
      divisa = Divisa.find_by(id: params[:divisa_id])
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Seleccione una divisa extranjera activa.'] unless divisa&.estado && !divisa.is_principal
      configuracion = ConfiguracionMonedaExtranjera.includes(:politicas_monedas_extranjeras)
        .where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha)
        .order(vigente_desde: :desc, version: :desc).first
      politica = configuracion&.politicas_monedas_extranjeras&.find { |item| item.evento_key == 'recibo_ingreso' }
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['No hay política FX de recibos publicada y vigente para la fecha seleccionada.'] unless politica

      cuentas_bancarias = CuentaBancaria.includes(:cuenta_contable)
        .where(estado: true, divisa_id: divisa.id).order(:id).filter_map do |cuenta_bancaria|
          cuenta = cuenta_bancaria.cuenta_contable
          control = cuenta&.cuenta_control
          next unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
            cuenta.grupo_cuenta&.grupo.to_i == 1 && control&.estado? && control.is_control == true &&
            control.grupo_cuenta_id == cuenta.grupo_cuenta_id

          { id: cuenta_bancaria.id, divisa_id: cuenta_bancaria.divisa_id, descripcion: cuenta_bancaria.info_completa,
            cuenta_contable_id: cuenta.id, cuenta_contable_codigo: cuenta.codigo }
        end
      render json: { data: {
        fecha: fecha_efectiva.iso8601, fecha_equivalente: fecha_efectiva.iso8601,
        divisa_id: divisa.id, divisa_codigo: divisa.code.presence || divisa.simbolo || divisa.nombre,
        fuente_tasa: politica.fuente_tasa, configuracion_id: configuracion.id,
        configuracion_version: configuracion.version, cuentas_bancarias: cuentas_bancarias
      }, msg: [] }, status: :ok
      return
    end

    atributos = preview_recibo_params
    fecha = RecibosIngreso.fecha_efectiva_para(atributos)
    plantillas = PlantillaAsientoAutomatico.vigente('recibo_ingreso', fecha).where.not(publicada_at: nil)
      .includes(:lineas_plantillas_asientos_automaticos).to_a
    raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['No hay una plantilla publicada y vigente para previsualizar el recibo.'] if plantillas.empty?
    raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Hay más de una plantilla publicada y vigente para recibos.'] if plantillas.length > 1

    data = Contabilidad::AsientosAutomaticos::Previsualizador.new.previsualizar_borrador_recibo(
      plantilla: plantillas.first,
      atributos: atributos,
      fecha: fecha
    )
    render json: { data: data, msg: [] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
    Contabilidad::AsientosAutomaticos::CuentaNoResueltaError, Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
    Contabilidad::MonedaExtranjera::CobroRecibo::Error,
    Date::Error, ArgumentError => error
    render json: { data: nil, msg: Array(error.respond_to?(:errores) ? error.errores.presence || error.message : error.message) }, status: :unprocessable_entity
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
    unless request.post?
      unless tiene_permiso_recibo_ingreso?('revertir_recibo')
        return render json: { data: nil, msg: ['No tiene permiso para anular recibos de ingreso.'] }, status: :forbidden
      end

      resultado = RecibosIngreso.revertirRecibo(params)
      return resultado.send_response self
    end

    unless tiene_permiso_recibo_ingreso?('revertir_recibo')
      return render json: { data: nil, msg: ['No tiene permiso para revertir recibos de ingreso.'] }, status: :forbidden
    end

    atributos = if params[:reversion_recibo_ingreso].present?
      params.require(:reversion_recibo_ingreso).permit(:fecha_efectiva, :motivo, :request_key).to_h.symbolize_keys
    else
      params.permit(:fecha_efectiva, :motivo, :request_key).to_h.symbolize_keys
    end
    reversion = Contabilidad::AsientosAutomaticos::ReversorRecibo.new.revertir!(
      recibo_id: params.require(:id),
      tipo: params[:tipo].presence || 'by_id',
      fecha_efectiva: atributos[:fecha_efectiva],
      motivo: atributos[:motivo],
      request_key: atributos[:request_key],
      actor: current_user
    )
    render json: {
      data: {
        reversion: {
          id: reversion.id,
          recibo_id: reversion.recibos_ingreso_id,
          asiento_original_id: reversion.cabeza_asiento_original_id,
          asiento_reverso_id: reversion.cabeza_asiento_reverso_id,
          fecha_efectiva: reversion.fecha_efectiva,
          motivo: reversion.motivo
        },
        recibo: RecibosIngresoSerializer.to_hash(reversion.recibos_ingreso, { all: true })
      },
      msg: ['Recibo de ingreso revertido mediante un asiento compensatorio.']
    }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::AsientosAutomaticos::ReversorRecibo::Error,
    ActiveRecord::RecordNotUnique => error
    render json: { data: nil, msg: [error.message] }, status: :conflict
  end


  # DELETE /recibos_ingresos/1
  # Un recibo con detalles tiene efecto financiero (balances de facturas y cliente): borrarlo sin revertir dejaria los saldos
  # inconsistentes. Se rechaza con 409 y se indica la anulacion (revertir), que si restaura los saldos bajo lock.
  def destroy
    unless tiene_permiso_recibo_ingreso?('destroy')
      return render json: { data: nil, msg: ['No tiene permiso para eliminar recibos de ingreso.'] }, status: :forbidden
    end

    if recibo_contabilizado?(@recibos_ingreso)
      return render json: { data: nil, msg: ['El recibo ya tiene un asiento contabilizado; debe conservarse y revertirse mediante un asiento compensatorio.'] }, status: :conflict
    end

    if @recibos_ingreso.detalle_recibos.exists?
      resultado = Response.new
      resultado.add_msg('El recibo tiene efecto financiero y no se puede borrar: anúlelo para revertir los balances.')
      resultado.set_status(HTTP_STATUS_CODE[:conflict])
      return resultado.send_response self
    end

    resultado = borrar_entidad(@recibos_ingreso)
    if @recibos_ingreso.persisted? && resultado.get_data&.dig(:disabled) != true
      mensajes = @recibos_ingreso.errors.full_messages.presence || ['No se pudo eliminar el recibo de ingreso.']
      return render json: { data: nil, msg: mensajes }, status: :conflict
    end
    resultado.send_response self
  end

  private

  def tiene_permiso_recibo_ingreso?(accion)
    current_user && current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'recibo_ingreso' }, acciones: { descripcion: accion })
      .exists?
  end

  def tiene_permiso_asiento_automatico?(accion)
    current_user && current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'asiento_automatico' }, acciones: { descripcion: accion })
      .exists?
  end

  def preview_recibo_params
    params.permit(
      :opciones_fx, :divisa_id, :cliente_id, :bruto, :mora, :total, :forma_pago, :devuelta, :fecha_equivalente,
      detalle_recibos: %i[cabecera_factura_id pago_total deposito mora descripcion pago_a_tiempo],
      metodos_de_pago: %i[forma_pago monto divisa_id tasa_aplicada tasa_cambio_id cuenta_bancaria_id],
      distribuciones_fx: %i[cabecera_factura_id metodo_pago_indice importe_divisa]
    ).to_h.symbolize_keys
  end

  def recibo_contabilizado?(recibo)
    ContabilizacionAutomatica.where(
      evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: recibo.id, estado: 'procesada'
    ).exists?
  end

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
    permiso = if action_name == 'revertirRecibos' && !request.post?
      'recibo_ingreso_revertir_recibo'
    else
      PERMISO_POR_ACCION.fetch(action_name)
    end
    return if usuario && usuario.get_permisos.map { |registro| registro['permiso'] }.include?(permiso)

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
      contabilizacion_automatica_procesada: true,
    }
  end

  # Use callbacks to share common setup or constraints between actions.
  def set_recibos_ingreso
    respuesta = set_entidad(RecibosIngreso, params)
    @recibos_ingreso = respuesta.get_data
    return respuesta.send_response self if @recibos_ingreso.nil?
  end
end
