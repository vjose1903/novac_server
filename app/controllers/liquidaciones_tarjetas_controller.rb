class LiquidacionesTarjetasController < ApplicationController
  before_action :autorizar!

  def index
    page = [params[:page].to_i, 1].max
    per_page = (params[:per_page].presence || 20).to_i.clamp(1, 100)
    relation = LiquidacionTarjeta.includes(:cuenta_bancaria, :reversion).order(id: :desc)
    total = relation.count
    items = relation.offset((page - 1) * per_page).limit(per_page).map { |l| serializar(l) }
    render json: { data: items, msg: [], total_registros: total, total_paginas: (total.to_f / per_page).ceil }
  end

  def origenes
    datos = servicio.origenes(tipo: params[:tipo].to_s, search: params[:search], page: params[:page].presence || 1,
      per_page: params[:per_page].presence || 20)
    render json: { data: datos[:items], msg: [], total_registros: datos[:total_registros], total_paginas: datos[:total_paginas] }
  rescue Contabilidad::LiquidacionesTarjetas::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def create
    liquidacion = servicio.crear!(params, actor: current_user)
    render json: { data: serializar(liquidacion), msg: ['Tarjeta liquidada correctamente.'] }, status: :created
  rescue Contabilidad::LiquidacionesTarjetas::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def revertir
    reversa = servicio.revertir!(liquidacion_id: params[:id], params: params, actor: current_user)
    render json: { data: { id: reversa.id }, msg: ['Liquidación revertida correctamente.'] }
  rescue Contabilidad::LiquidacionesTarjetas::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def servicio
    @servicio ||= Contabilidad::LiquidacionesTarjetas.new
  end

  def autorizar!
    accion = { 'index' => 'read', 'origenes' => 'read', 'create' => 'create', 'revertir' => 'revertir' }.fetch(action_name)
    unless current_user
      return render json: { data: nil, msg: ['Debe iniciar sesión.'] }, status: :unauthorized
    end
    permitido = system_has_contabilidad == true && current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'liquidaciones_tarjetas' }, acciones: { descripcion: accion }).exists?
    return if permitido
    render json: { data: nil, msg: ['No tiene permiso para esta operación contable.'] }, status: :forbidden
  end

  def serializar(l)
    { id: l.id, origen_type: l.origen_type, origen_id: l.origen_id, fecha_efectiva: l.fecha_efectiva,
      bruto: l.bruto, comision: l.comision, neto: l.neto, evidencia: l.evidencia,
      cuenta_bancaria_id: l.cuenta_bancaria_id, banco: l.cuenta_bancaria&.info_completa,
      estado: l.reversion ? 'revertida' : 'liquidada', reversion_id: l.reversion&.id }
  end
end
