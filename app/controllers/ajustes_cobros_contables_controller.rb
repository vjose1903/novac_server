class AjustesCobrosContablesController < ApplicationController
  before_action :autorizar!

  def index
    scope = AjusteCobroContable.includes(:cliente, :cabecera_factura, :reversion, :cuenta_contable_documento, :cuenta_contable_descuento).order(id: :desc)
    responder_lista(scope) do |a|
      { id: a.id, factura_id: a.cabecera_factura_id, numero: a.cabecera_factura.numero_comprobante,
        cliente: a.cliente.nombre_completo, fecha_efectiva: a.fecha_efectiva, monto: a.monto, motivo: a.motivo,
        evidencia: a.evidencia, cuenta_documento: a.cuenta_contable_documento.label, cuenta_descuento: a.cuenta_contable_descuento.label,
        reversion: a.reversion && { fecha: a.reversion.fecha_efectiva, motivo: a.reversion.motivo } }
    end
  end

  def documentos
    principal = Divisa.where(estado: true, is_principal: true).to_a
    return error!('Configure una moneda funcional DOP única.') unless principal.one? && principal.first.code.to_s.upcase == 'DOP'
    scope = CabeceraFactura.where(tipo: 'venta', condicion: 'Crédito', estado: true, divisa_id: principal.first.id,
      is_external: [false, nil], is_nota: [false, nil], is_adelantada: [false, nil]).where('balance > 0').order(id: :desc)
    if params[:search].present?
      s = "%#{CabeceraFactura.sanitize_sql_like(params[:search].to_s.strip)}%"
      scope = scope.where('CAST(numero_factura AS text) ILIKE ? OR numero_comprobante ILIKE ?', s, s)
    end
    responder_lista(scope) do |f|
      { id: f.id, numero: f.numero_comprobante, cliente: f.cliente&.nombre_completo, fecha: f.fecha_equivalente.to_date, saldo: f.balance }
    end
  end

  def create
    p = params.permit(:cabecera_factura_id, :fecha_efectiva, :monto, :motivo, :evidencia, :request_key)
    responder { servicio.registrar!(p, actor: current_user) }
  end

  def revertir
    p = params.permit(:fecha_efectiva, :motivo, :evidencia, :request_key)
    responder { servicio.revertir!(params[:id], p, actor: current_user) }
  end

  private

  def servicio; @servicio ||= Contabilidad::AjustesCobros.new; end

  def autorizar!
    accion = { 'index' => 'read', 'documentos' => 'read', 'create' => 'create', 'revertir' => 'reverse' }.fetch(action_name)
    return render json: { data: nil, msg: ['Debe iniciar sesión.'] }, status: :unauthorized unless current_user
    permitido = system_has_contabilidad == true && current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'ajustes_cobros_contables' }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para esta operación contable.'] }, status: :forbidden unless permitido
  end

  def responder_lista(scope)
    page = [params[:page].to_i, 1].max
    per_page = (params[:per_page].presence || 20).to_i.clamp(1, 100)
    total = scope.count
    data = scope.offset((page - 1) * per_page).limit(per_page).map { |r| yield r }
    render json: { data: data, msg: [], total_registros: total, total_paginas: (total.to_f / per_page).ceil }
  end

  def responder
    r = yield
    render json: { data: { id: r.id }, msg: ['Operación registrada correctamente.'] }, status: :created
  rescue Contabilidad::AjustesCobros::Error, ArgumentError, TypeError, Date::Error => e
    error!(e.message)
  end

  def error!(mensaje)
    render json: { data: nil, msg: [mensaje] }, status: :unprocessable_entity
  end
end
