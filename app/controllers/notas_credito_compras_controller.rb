class NotasCreditoComprasController < ApplicationController
  CAMPOS_CONTROLADOS_POR_SERVIDOR = %i[
    id created_at updated_at
    estado estado_captura estado_contable contabilizada contabilizada_at
    cabeza_asiento_contable_id contabilizacion_automatica_id balance subledger afecta_saldo
    importe_funcional_estimado tasa_factura_snapshot divisa_id tasa_cambio_id divisa_codigo_snapshot
    importe_total importe_base_origen_snapshot importe_descuento_origen_snapshot importe_itbis_origen_snapshot
    importe_total_origen_snapshot cantidad_origen_snapshot cantidad_base_origen_snapshot cantidad_base
    importe_total_funcional_origen_snapshot importe_itbis_funcional_origen_snapshot importe_descuento_funcional_origen_snapshot
    cantidad_wac_origen_snapshot costo_unitario_wac_funcional_snapshot valor_wac_funcional_snapshot
    movimiento_inventario_valorizado_id calcular_itbis_snapshot tasa_documento_suplidor_snapshot
    codigo_origen_snapshot descripcion_origen_snapshot unidad_origen_snapshot
    request_fingerprint user_id registrado_por_id disposicion_local
  ].freeze

  before_action :authorize_action!

  def index
    notas = NotaCreditoCompra.includes(:cabecera_factura, :suplidor, :user, :disposicion_local, :detalles)
      .order(fecha_equivalente: :desc, id: :desc)
    notas = notas.where(cabecera_factura_id: params[:cabecera_factura_id]) if params[:cabecera_factura_id].present?
    notas = notas.where(suplidor_id: params[:suplidor_id]) if params[:suplidor_id].present?
    render json: { data: notas.map { |nota| serializar(nota) }, msg: [] }, status: :ok
  end

  def create
    body = params.require(:nota_credito_compra)
    detalle_body = body[:detalles]
    detalle_controlado = detalle_body.is_a?(Array) && detalle_body.any? do |detalle|
      CAMPOS_CONTROLADOS_POR_SERVIDOR.any? { |campo| detalle.key?(campo) }
    end
    if CAMPOS_CONTROLADOS_POR_SERVIDOR.any? { |campo| body.key?(campo) } || detalle_controlado
      return render json: { data: nil, msg: ['La API de recepción no permite asignar estados, snapshots contables ni modificar saldos; esos campos los calcula el servidor.'] }, status: :unprocessable_entity
    end

    atributos = body.permit(:idempotency_key, :cabecera_factura_id, :suplidor_id, :numero_documento,
      :tipo_documento, :fecha_documento, :fecha_equivalente, :importe_divisa,
      :tasa_documento_suplidor, :descripcion,
      detalles: %i[detalle_factura_id naturaleza cantidad_documento importe_base importe_descuento importe_itbis importe_otros])
    nota = Contabilidad::RegistrarNotaCreditoCompra.call(params: atributos, actor: current_user)
    mensaje = if nota.dispuesta?
      nota.tipo_documento == 'electronico' ?
        'La captura ya fue marcada como no aplicable localmente. Esto no anula el documento electrónico externo.' :
        'La captura ya fue marcada como no aplicable localmente; no se anuló el documento del suplidor.'
    elsif !nota.detalles.exists?
      'La captura se registró sin desglose por línea; no se puede contabilizar hasta completar ese requisito.'
    else
      'Nota recibida y registrada como pendiente de contabilizar; no afecta saldo ni subledger.'
    end
    render json: { data: serializar(nota), msg: [mensaje] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::RegistrarNotaCreditoCompra::Error,
    ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
    status = error.is_a?(ActionController::ParameterMissing) ? :bad_request : :unprocessable_entity
    mensajes = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    render json: { data: nil, msg: mensajes }, status: status
  end

  def disponer
    body = params.require(:disposicion)
    atributos = body.permit(:request_key, :fecha_disposicion, :motivo)
    disposicion = Contabilidad::DisponerNotaCreditoCompra.call(
      nota_id: params[:id], params: atributos, actor: current_user
    )
    nota = disposicion.nota_credito_compra
    nota.association(:disposicion_local).reset
    render json: {
      data: serializar(nota),
      msg: [nota.tipo_documento == 'electronico' ?
        'La captura se marcó como no aplicable localmente. Esto no anula el documento electrónico externo.' :
        'La captura se marcó como no aplicable localmente; no se anuló el documento del suplidor.']
    }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::DisponerNotaCreditoCompra::Error,
    ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
    status = error.is_a?(ActionController::ParameterMissing) ? :bad_request : :unprocessable_entity
    mensajes = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    render json: { data: nil, msg: mensajes }, status: status
  end

  def procesar
    nota = NotaCreditoCompra.find(params[:id])
    asiento = if nota.local_contable?
      Contabilidad::NotaCreditoCompraLocal.new.procesar!(nota: nota, actor: current_user)
    else
      Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.procesar!(nota: nota, usuario_creador_id: current_user.id)
    end
    nota.reload
    render json: { data: serializar(nota), msg: ['La nota de crédito se contabilizó correctamente.'], asiento_id: asiento&.id }, status: :ok
  rescue Contabilidad::NotaCreditoCompraLocal::Error, Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ActiveRecord::RecordNotFound => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def revertir
    body = params.require(:reversion)
    atributos = body.permit(:request_key, :fecha_efectiva, :motivo)
    nota = NotaCreditoCompra.find(params[:id])
    if nota.local_contable?
      Contabilidad::NotaCreditoCompraLocal.new.revertir!(nota_id: nota.id, params: atributos, actor: current_user)
    else
      Contabilidad::RevertirNotaCreditoCompraCxpFx.call(nota_id: nota.id, params: atributos, actor: current_user)
    end
    nota.reload
    render json: { data: serializar(nota), msg: ['La nota de crédito se revirtió correctamente.'] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::RevertirNotaCreditoCompraCxpFx::Error, Contabilidad::NotaCreditoCompraLocal::Error,
    ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
    status = error.is_a?(ActionController::ParameterMissing) ? :bad_request : :unprocessable_entity
    render json: { data: nil, msg: [error.message] }, status: status
  end

  private

  def authorize_action!
    unless current_user
      render json: { data: nil, msg: ['Para registrar o consultar notas de crédito de compra debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    unless system_has_contabilidad == true
      render json: { data: nil, msg: ['El registro de notas de crédito de compra requiere contabilidad activa.'] }, status: :conflict
      return
    end

    accion = { 'index' => 'read_all', 'create' => 'create', 'disponer' => 'disponer',
      'procesar' => 'procesar', 'revertir' => 'revertir' }.fetch(action_name)
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'notas_credito_compras' }, acciones: { descripcion: accion }).exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para consultar o registrar notas de crédito de compra.'] }, status: :forbidden
  end

  def serializar(nota)
    data = {
      id: nota.id,
      cabecera_factura_id: nota.cabecera_factura_id,
      suplidor_id: nota.suplidor_id,
      numero_documento: nota.numero_documento,
      tipo_documento: nota.tipo_documento,
      fecha_documento: nota.fecha_documento,
      fecha_equivalente: nota.fecha_equivalente,
      divisa_id: nota.divisa_id,
      divisa_codigo_snapshot: nota.divisa_codigo_snapshot,
      importe_divisa: nota.importe_divisa,
      tasa_factura_snapshot: nota.tasa_factura_snapshot,
      tasa_documento_suplidor_snapshot: nota.tasa_documento_suplidor_snapshot,
      importe_funcional_estimado: nota.importe_funcional_estimado,
      detalle_completo: nota.detalles.exists?,
      detalles: nota.detalles.order(:id).map { |detalle| serializar_detalle(detalle) },
      descripcion: nota.descripcion,
      estado_captura: nota.dispuesta? ? 'no_aplicar_localmente' : 'activa',
      estado_contable: nota.estado_contable,
      contabilizada: nota.contabilizada?,
      afecta_saldo: nota.contabilizada? && !nota.revertida?,
      registrado_por_id: nota.user_id,
      factura: { id: nota.cabecera_factura_id, secuencia: nota.cabecera_factura.numero_factura,
        numero_factura: nota.cabecera_factura.numero_factura },
      suplidor: { id: nota.suplidor_id, nombre: nota.suplidor.nombre }
    }
    if nota.dispuesta?
      data[:disposicion_local] = {
        fecha: nota.disposicion_local.fecha_disposicion,
        motivo: nota.disposicion_local.motivo,
        user_id: nota.disposicion_local.user_id,
        request_key: nota.disposicion_local.request_key,
        anula_documento_externo: false
      }
    end
    data
  end

  def serializar_detalle(detalle)
    {
      id: detalle.id,
      detalle_factura_id: detalle.detalle_factura_id,
      naturaleza: detalle.naturaleza,
      codigo_origen_snapshot: detalle.codigo_origen_snapshot,
      descripcion_origen_snapshot: detalle.descripcion_origen_snapshot,
      unidad_origen_snapshot: detalle.unidad_origen_snapshot,
      cantidad_documento: detalle.cantidad_documento,
      cantidad_base: detalle.cantidad_base,
      cantidad_origen_snapshot: detalle.cantidad_origen_snapshot,
      cantidad_base_origen_snapshot: detalle.cantidad_base_origen_snapshot,
      importe_base_origen_snapshot: detalle.importe_base_origen_snapshot,
      importe_descuento_origen_snapshot: detalle.importe_descuento_origen_snapshot,
      importe_itbis_origen_snapshot: detalle.importe_itbis_origen_snapshot,
      importe_total_origen_snapshot: detalle.importe_total_origen_snapshot,
      importe_total_funcional_origen_snapshot: detalle.importe_total_funcional_origen_snapshot,
      importe_itbis_funcional_origen_snapshot: detalle.importe_itbis_funcional_origen_snapshot,
      importe_descuento_funcional_origen_snapshot: detalle.importe_descuento_funcional_origen_snapshot,
      calcular_itbis_snapshot: detalle.calcular_itbis_snapshot,
      importe_base: detalle.importe_base,
      importe_descuento: detalle.importe_descuento,
      importe_itbis: detalle.importe_itbis,
      importe_otros: detalle.importe_otros,
      cargo_indirecto_origen_divisa_snapshot: detalle.cargo_indirecto_origen_divisa_snapshot,
      importe_total: detalle.importe_total,
      divisa_codigo_snapshot: detalle.divisa_codigo_snapshot,
      tasa_factura_snapshot: detalle.tasa_factura_snapshot,
      movimiento_inventario_valorizado_id: detalle.movimiento_inventario_valorizado_id,
      cantidad_wac_origen_snapshot: detalle.cantidad_wac_origen_snapshot,
      costo_unitario_wac_funcional_snapshot: detalle.costo_unitario_wac_funcional_snapshot,
      valor_wac_funcional_snapshot: detalle.valor_wac_funcional_snapshot
    }
  end
end
