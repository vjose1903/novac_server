class RetencionesAplicadasContablesController < ApplicationController
  before_action :autorizar!

  def index
    scope = RetencionAplicadaContable.includes(:tercero, :cabecera_factura, :reversion).order(id: :desc)
    scope = scope.where(tipo_tercero: params[:tipo_tercero]) if params[:tipo_tercero].present? && %w[cliente suplidor].include?(params[:tipo_tercero])
    responder_lista(scope) { |r| serializar(r) }
  end

  def documentos
    tipo = params[:tipo_tercero].to_s
    return error!('Tipo de tercero inválido.') unless %w[cliente suplidor].include?(tipo)
    cliente = tipo == 'cliente'
    facturas = CabeceraFactura.where(tipo: cliente ? 'venta' : 'compra', condicion: 'Crédito', estado: true,
      is_external: [false, nil], is_nota: [false, nil]).where('balance > 0')
    if params[:search].present?
      facturas = facturas.where('CAST(numero_factura AS text) ILIKE ? OR numero_comprobante ILIKE ?',
        "%#{CabeceraFactura.sanitize_sql_like(params[:search].to_s.strip)}%", "%#{CabeceraFactura.sanitize_sql_like(params[:search].to_s.strip)}%")
    end
    scope = EvidenciaFiscal.where(documento_type: 'CabeceraFactura', documento_id: facturas.select(:id), formato: cliente ? '607' : '606')
      .where("documento_snapshot->>'moneda' = 'DOP'")
      .where("NOT EXISTS (SELECT 1 FROM evidencias_fiscales posteriores WHERE posteriores.documento_type = evidencias_fiscales.documento_type AND posteriores.documento_id = evidencias_fiscales.documento_id AND posteriores.version > evidencias_fiscales.version)")
      .order(id: :desc)
    responder_lista(scope) do |e|
      factura = facturas.find_by(id: e.documento_id)
      tercero = cliente ? factura&.cliente : factura&.suplidor
      next unless factura && tercero
      { evidencia_fiscal_id: e.id, factura_id: factura.id, numero: factura.numero_comprobante, tercero: tercero.nombre_completo,
        fecha: factura.fecha_equivalente.to_date, saldo: factura.balance, itbis: e.documento_snapshot['itbis'] }
    end
  end

  def create
    p = params.permit(:evidencia_fiscal_id, :tipo, :codigo_isr, :fecha_efectiva, :monto, :evidencia, :request_key)
    responder { servicio.registrar!(p, actor: current_user) }
  end

  def revertir
    p = params.permit(:fecha_efectiva, :motivo, :evidencia, :request_key)
    responder { servicio.revertir!(params[:id], p, actor: current_user) }
  end

  private

  def servicio; @servicio ||= Contabilidad::RetencionesAplicadas.new; end

  def autorizar!
    accion = { 'index' => 'read', 'documentos' => 'read', 'create' => 'create', 'revertir' => 'reverse' }.fetch(action_name)
    return render json: { data: nil, msg: ['Debe iniciar sesión.'] }, status: :unauthorized unless current_user
    permitido = system_has_contabilidad == true && current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'retenciones_aplicadas_contables' }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para esta operación contable.'] }, status: :forbidden unless permitido
  end

  def responder_lista(scope)
    page = [params[:page].to_i, 1].max
    per_page = (params[:per_page].presence || 20).to_i.clamp(1, 100)
    total = scope.count
    data = scope.offset((page - 1) * per_page).limit(per_page).filter_map { |r| yield r }
    render json: { data: data, msg: [], total_registros: total, total_paginas: (total.to_f / per_page).ceil }
  end

  def serializar(r)
    { id: r.id, tipo: r.tipo, tipo_tercero: r.tipo_tercero, tercero: r.tercero.nombre_completo,
      factura_id: r.cabecera_factura_id, numero: r.cabecera_factura.numero_comprobante, monto: r.monto,
      fecha_efectiva: r.fecha_efectiva, codigo_isr: r.codigo_isr, evidencia: r.evidencia,
      cuenta_documento: r.cuenta_contable_documento.label, cuenta_retencion: r.cuenta_contable_retencion.label,
      reversion: r.reversion && { fecha: r.reversion.fecha_efectiva, motivo: r.reversion.motivo } }
  end

  def responder
    r = yield
    render json: { data: { id: r.id }, msg: ['Operación registrada correctamente.'] }, status: :created
  rescue Contabilidad::RetencionesAplicadas::Error, ArgumentError, TypeError, Date::Error => e
    error!(e.message)
  end

  def error!(mensaje)
    render json: { data: nil, msg: [mensaje] }, status: :unprocessable_entity
  end
end
