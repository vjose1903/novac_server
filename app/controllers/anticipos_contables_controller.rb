class AnticiposContablesController < ApplicationController
  before_action :autorizar!

  def index
    fecha = fecha_corte
    scope = AnticipoContable.where('anticipos_contables.fecha_efectiva <= ?', fecha).order(id: :desc)
    if params[:tipo].present?
      return error!('Tipo inválido.') unless %w[cliente suplidor].include?(params[:tipo])
      scope = scope.where(tipo: params[:tipo])
    end
    page = [params[:page].to_i, 1].max
    per_page = (params[:per_page].presence || 20).to_i.clamp(1, 100)
    total = scope.count
    rows = scope.offset((page - 1) * per_page).limit(per_page).map { |a| serializar(a, fecha) }
    # El resumen usa el mismo corte y conserva separados los terceros y las monedas.
    saldos = scope.reorder(nil).group(:tipo, :tercero_type, :tercero_id, :divisa_id, :codigo_divisa).sum(:monto)
    usados = AplicacionAnticipoContable.joins(:anticipo_contable).merge(scope.reorder(nil)).where('aplicaciones_anticipos_contables.fecha_efectiva <= ?', fecha)
      .where.not(aplicaciones_anticipos_contables: { id: ReversionAnticipoContable.where('fecha_efectiva <= ?', fecha).where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id) })
      .group('anticipos_contables.tipo', 'anticipos_contables.tercero_type', 'anticipos_contables.tercero_id', 'anticipos_contables.divisa_id', 'anticipos_contables.codigo_divisa').sum('aplicaciones_anticipos_contables.monto')
    devueltos = DevolucionAnticipoContable.joins(:anticipo_contable).merge(scope.reorder(nil)).where('devoluciones_anticipos_contables.fecha_efectiva <= ?', fecha)
      .where.not(devoluciones_anticipos_contables: { id: ReversionAnticipoContable.where('fecha_efectiva <= ?', fecha).where.not(devolucion_anticipo_contable_id: nil).select(:devolucion_anticipo_contable_id) })
      .group('anticipos_contables.tipo', 'anticipos_contables.tercero_type', 'anticipos_contables.tercero_id', 'anticipos_contables.divisa_id', 'anticipos_contables.codigo_divisa').sum('devoluciones_anticipos_contables.monto')
    anulados = AnticipoContable.joins(:reversiones).merge(scope.reorder(nil)).where(reversiones_anticipos_contables: { revierte_origen: true })
      .where('reversiones_anticipos_contables.fecha_efectiva <= ?', fecha)
      .group('anticipos_contables.tipo', 'anticipos_contables.tercero_type', 'anticipos_contables.tercero_id', 'anticipos_contables.divisa_id', 'anticipos_contables.codigo_divisa').sum('anticipos_contables.monto')
    resumen = saldos.map do |(tipo, _clase, tercero_id, divisa_id, codigo), monto|
      key = [tipo, _clase, tercero_id, divisa_id, codigo]
      { tipo: tipo, tercero_id: tercero_id, divisa_id: divisa_id, divisa: codigo,
        saldo: monto - usados.fetch(key, 0) - devueltos.fetch(key, 0) - anulados.fetch(key, 0) }
    end
    render json: { data: rows, msg: [], fecha_corte: fecha, saldos_por_tercero: resumen,
      total_registros: total, total_paginas: (total.to_f / per_page).ceil }
  rescue Date::Error
    error!('Fecha de corte inválida.')
  end

  def show
    fecha = fecha_corte
    a = AnticipoContable.find(params[:id])
    movimientos = []
    a.aplicaciones.order(:fecha_efectiva, :id).each do |m|
      movimientos << movimiento(m, 'aplicacion', a.reversiones.where('fecha_efectiva <= ?', fecha).find_by(aplicacion_anticipo_contable_id: m.id))
    end
    a.devoluciones.order(:fecha_efectiva, :id).each do |m|
      movimientos << movimiento(m, 'devolucion', a.reversiones.where('fecha_efectiva <= ?', fecha).find_by(devolucion_anticipo_contable_id: m.id))
    end
    movimientos = movimientos.select { |m| m[:fecha_efectiva] <= fecha }
    render json: { data: serializar(a, fecha).merge(movimientos: movimientos.sort_by { |m| [m[:fecha_efectiva], m[:id]] },
      reversiones: a.reversiones.where('fecha_efectiva <= ?', fecha).order(:fecha_efectiva, :id)
        .map { |r| { clase: r.revierte_origen? ? 'origen' : r.aplicacion_anticipo_contable_id ? 'aplicacion' : 'devolucion',
          movimiento_id: r.aplicacion_anticipo_contable_id || r.devolucion_anticipo_contable_id || a.id,
          fecha_efectiva: r.fecha_efectiva, motivo: r.motivo } }), msg: [] }
  rescue ActiveRecord::RecordNotFound
    error!('El anticipo no existe.')
  rescue Date::Error
    error!('Fecha de corte inválida.')
  end

  def terceros
    tipo = params[:tipo].to_s
    return error!('Tipo inválido.') unless %w[cliente suplidor].include?(tipo)
    clase = tipo == 'cliente' ? Cliente : Suplidor
    scope = clase.where(estado: true).order(:id)
    if params[:search].present?
      search = "%#{clase.sanitize_sql_like(params[:search].to_s.strip)}%"
      scope = scope.where('nombre ILIKE ?', search)
    end
    page = [params[:page].to_i, 1].max
    per_page = (params[:per_page].presence || 20).to_i.clamp(1, 100)
    total = scope.count
    data = scope.offset((page - 1) * per_page).limit(per_page).map { |t| { id: t.id, nombre: t.nombre_completo } }
    render json: { data: data, msg: [], total_registros: total, total_paginas: (total.to_f / per_page).ceil }
  end

  def documentos
    data = servicio.documentos(params[:id], search: params[:search], page: params[:page].presence || 1,
      per_page: params[:per_page].presence || 20)
    render json: { data: data[:items], msg: [], total_registros: data[:total_registros], total_paginas: data[:total_paginas] }
  rescue ActiveRecord::RecordNotFound, Contabilidad::Anticipos::Error => e
    error!(e.message)
  end

  def create
    responder { servicio.crear!(params, actor: current_user) }
  end

  def aplicar
    responder { servicio.aplicar!(params[:id], params, actor: current_user) }
  end

  def devolver
    responder { servicio.devolver!(params[:id], params, actor: current_user) }
  end

  def revertir
    responder { servicio.revertir!(params[:id], params, actor: current_user) }
  end

  private

  def servicio; @servicio ||= Contabilidad::Anticipos.new; end

  def autorizar!
    accion = { 'index' => 'read', 'show' => 'read', 'terceros' => 'read', 'documentos' => 'read', 'create' => 'create',
      'aplicar' => 'apply', 'devolver' => 'refund', 'revertir' => 'reverse' }.fetch(action_name)
    return render json: { data: nil, msg: ['Debe iniciar sesión.'] }, status: :unauthorized unless current_user
    permitido = system_has_contabilidad == true && current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'anticipos_contables' }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para esta operación contable.'] }, status: :forbidden unless permitido
  end

  def responder
    registro = yield
    render json: { data: { id: registro.id }, msg: ['Operación registrada correctamente.'] }, status: :created
  rescue Contabilidad::Anticipos::Error, ArgumentError, TypeError, Date::Error => e
    error!(e.message)
  end

  def fecha_corte
    params[:fecha_corte].present? ? Date.iso8601(params[:fecha_corte].to_s) : Date.current
  end

  def serializar(a, fecha)
    { id: a.id, tipo: a.tipo, tercero_id: a.tercero_id, tercero: a.tercero&.nombre_completo,
      divisa: a.codigo_divisa, fecha_efectiva: a.fecha_efectiva, monto: a.monto, saldo: a.saldo(fecha), evidencia: a.evidencia,
      revertido: a.reversiones.where('fecha_efectiva <= ?', fecha).exists?(revierte_origen: true) }
  end

  def movimiento(m, clase, reversa)
    { id: m.id, clase: clase, fecha_efectiva: m.fecha_efectiva, monto: m.monto, evidencia: m.evidencia,
      cabecera_factura_id: clase == 'aplicacion' ? m.cabecera_factura_id : nil, revertido: reversa.present? }
  end

  def error!(mensaje)
    render json: { data: nil, msg: [mensaje] }, status: :unprocessable_entity
  end
end
