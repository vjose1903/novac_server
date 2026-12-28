include ActionView::Helpers::NumberHelper

class CabeceraFacturasController < ApplicationController
  before_action :set_cabecera_factura, only: [:show, :update, :destroy, :remplace_encf]
  before_action :validate_date_dgii,   only: [:remplace_encf]
  before_action :validate_travel_invoice!, only: [:create, :update, :updateMovimientosViaje]
  before_action :validate_travel_module_enabled!, only: [:updateMovimientosViaje, :convertir_a_viaje, :desasignar_viaje, :editar_fecha_viaje, :transferir_viaje]
  # GET /cabecera_facturas
  def index
    optional_params = get_parametros_opcionales
    return Response.new(params, nil, CabeceraFactura.all.where({ estado: true}).order('id DESC'), nil, optional_params, CabeceraFactura.models_includes_for(optional_params)).send_response self
  end

  # GET /cabecera_facturas/1
  def show
    optional_params = get_parametros_opcionales
    return Response.new(params, nil, @cabecera_factura, nil, optional_params, CabeceraFactura.models_includes_for(optional_params)).send_response self
  end

  def custom_route
    resultado              = Response.new()
    ruta_complemento       = params[:ruta_complemento]

    case ruta_complemento
    when 'politica_costeo_compra'
      autorizado = current_user && current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'factura_compra' }, acciones: { descripcion: %w[create update] }).exists?
      return render json: { data: nil, msg: ['No tiene permiso para consultar la política de compra.'] }, status: :forbidden unless autorizado

      politica = ConfiguracionInventarioCosteo.find_by(singleton_key: 'principal')
      return render json: { data: { cargos_indirectos: politica&.cargos_indirectos, base_prorrateo: politica&.base_prorrateo,
        itbis_recuperable: politica&.itbis_recuperable }, msg: [] }
    when 'get_group'
      resultado = CabeceraFactura.get_group_facturas_by_id(params)
    when 'get_documentos'
      resultado = CabeceraFactura.get_facturas_by_params(params, set_paginate_options(params), get_parametros_opcionales)
    when 'viajes'
      resultado = CabeceraFactura.get_viajes_by_completar(params, set_paginate_options(params), get_parametros_opcionales)
    when 'transferibles'
      resultado = CabeceraFactura.get_facturas_transferibles(params, set_paginate_options(params), get_parametros_opcionales)
    when 'comprobar_serial'
      resultado = CabeceraFactura.comprobar_serial(params)
    when 'can_update'
      resultado = CabeceraFactura.verificate_can_update_factura(params["id"])
    when 'delete'
      resultado = CabeceraFactura.delete_documentos(params)
    else
      resultado.add_msg('Ruta no encontrada.')
      resultado.set_status(HTTP_STATUS_CODE[:not_implemented])
    end

    resultado.send_response self
  end

  def delete_documento_idempotente
    CabeceraFactura.delete_documento_idempotente(params).send_response self
  end

  def remplace_encf
    if system_has_contabilidad == true
      permitido = current_user&.roles_permisos_acciones&.joins(permiso_accion: %i[permiso accion])
        &.where(permisos: { descripcion: 'reemplazo_fiscal_electronico' }, acciones: { descripcion: 'create' })&.exists?
      return render json: { data: nil, msg: ['No tiene permiso para reemplazar comprobantes.'] }, status: :forbidden unless permitido
      begin
        reemplazo = Contabilidad::ReemplazoFiscalElectronico.crear!(factura_id: @cabecera_factura.id,
          clave: params[:clave], motivo: params[:motivo], actor: current_user)
        return render json: { data: { id: reemplazo.factura_fiscal_id, reemplazo_id: reemplazo.id, estado: reemplazo.estado,
          dgii_print_mode: reemplazo.estado == 'aplicado' ? 'normal' : reemplazo.estado == 'rechazado' ? 'blocked' : 'wait' }, msg: ['Reemplazo fiscal registrado.'] }
      rescue Contabilidad::ReemplazoFiscalElectronico::Error, PeriodoFiscal::PeriodoCerradoError, ActiveRecord::RecordInvalid => error
        return render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
      end
    end
    resultado = CabeceraFactura.encf_remplace(@cabecera_factura)
    resultado.send_response self
  end

  def updateMovimientosViaje
		resultado = CabeceraFactura.update_movimientos_viaje(params)
		resultado.send_response self
	end

  def convertir_a_viaje
    resultado = CabeceraFactura.convertir_a_viaje(params)
    resultado.send_response self
  end

  def desasignar_viaje
    resultado = CabeceraFactura.desasignar_viaje(params)
    resultado.send_response self
  end

  def editar_fecha_viaje
    resultado = CabeceraFactura.editar_fecha_viaje(params)
    resultado.send_response self
  end

  def transferir_viaje
    resultado = CabeceraFactura.transferir_viaje(params)
    resultado.send_response self
  end

  def getFacturasByClienteIdAndEstado
    resultado = CabeceraFactura.get_facturas_by_cliente_id_and_estado(params, parse_pagination_params(params))
    resultado.send_response self
  end

  def getFacturasByClienteId
    facturas = CabeceraFactura.where(cliente_id: params[:id], estado: true).order('cabecera_facturas.id DESC')
    resultado = Response.new(parse_pagination_params(params))

    if facturas.exists?
      resultado.set_data(facturas, { all: true }, CabeceraFactura.models_includes)
    else
      resultado.set_data([])
      resultado.add_msg('El cliente buscado no tiene facturas registradas.')
      resultado.set_status(HTTP_STATUS_CODE[:ok])
    end

    resultado.send_response self
  end

  def cancelarFactura
    resultado = CabeceraFactura.delete_documentos(params.merge(ids: params[:id], tipo: 'anular'))
    resultado.send_response self
  end

  # POST /cabecera_facturas
  def create
    resultado = CabeceraFactura.create_factura(params, true)
    resultado.send_response self
  end

  # PATCH /cabecera_facturas/1
  def update
    resultado = CabeceraFactura.updateFactura(params)
    resultado.send_response self
  end


  def get_parametros_opcionales
    return {
      all: true,
      actual_price:         validate_optional_param(params, 'actual_price') ?         params['actual_price'].to_boolean       : false,
      movimientos_viaje:    validate_optional_param(params, 'movimientos_viaje') ?    params['movimientos_viaje'].to_boolean  : false,
      marca_modelo_anio:    validate_optional_param(params, 'marca_modelo_anio') ?    params['marca_modelo_anio'].to_boolean  : false,
      articulo_in_detalle:  validate_optional_param(params, 'articulo_in_detalle') ?  params['articulo_in_detalle'].to_boolean  : false,
    }
  end

  private

  def validate_travel_module_enabled!
    return if FirebaseConfigurationService.travel_module_enabled?(params[:empresa_id].presence || request.headers['X-Empresa-Id'])

    resultado = Response.new
    resultado.add_msg('El módulo de viajes no está habilitado.')
    resultado.set_status(HTTP_STATUS_CODE[:conflict])
    resultado.send_response self
  end

  def validate_travel_invoice!
    return if FirebaseConfigurationService.travel_module_enabled?(params[:empresa_id].presence || request.headers['X-Empresa-Id'])
    return unless ActiveModel::Type::Boolean.new.cast(params[:is_viaje]) || params[:movimientos_viaje].present?

    params[:is_viaje] = false
    params[:fecha_viaje] = nil
    params[:movimientos_viaje] = []
  end

  # Use callbacks to share common setup or constraints between actions.
  def set_cabecera_factura
    respuesta         = set_entidad(CabeceraFactura, params)
    @cabecera_factura = respuesta.get_data

    return respuesta.send_response self if @cabecera_factura.nil?
  end

  def validate_date_dgii
    dgii_cert_date = ENV['DGII_CERTIFICATION_DATE']

    if dgii_cert_date.nil?
      msg_error = 'Variable de entorno DGII_CERTIFICATION_DATE no configurada.'
      return Response.new(params, HTTP_STATUS_CODE[:internal_server_error], nil, [msg_error]).send_response self
    end

    begin
      fecha_certificacion = Date.parse(dgii_cert_date)
      fecha_factura       = Date.parse(@cabecera_factura.fecha_equivalente.to_s)

      if fecha_factura < fecha_certificacion
        msg_error = 'Solo se pueden reemplazar facturas luego de la fecha de certificación con la dgii'
        return Response.new(params, HTTP_STATUS_CODE[:bad_request], nil, [msg_error]).send_response self
      end
    rescue ArgumentError => e
      msg_error = 'Error al procesar las fechas: formato inválido'
      return Response.new(params, HTTP_STATUS_CODE[:bad_request], nil, [msg_error]).send_response self
    end
  end

end
