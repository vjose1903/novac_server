class ContabilizacionesPendientesController < ApplicationController
  before_action :autorizar!

  def index
    estados = %w[pendiente procesando fallida]
    if params[:estado].present?
      return render json: { data: nil, msg: ['Estado inválido.'] }, status: :unprocessable_entity unless estados.include?(params[:estado])
      estados = [params[:estado]]
    end
    pagina = [params[:page].to_i, 1].max
    por_pagina = params[:per_page].present? ? params[:per_page].to_i.clamp(1, 100) : 20
    alcance = ContabilizacionAutomatica.where(estado: estados)
    solicitudes = SolicitudContablePendiente.where(estado: 'pendiente')
    solicitudes = solicitudes.none if params[:estado].present? && params[:estado] != 'fallida'
    total_eventos = alcance.count
    total = total_eventos + solicitudes.count
    servicio = Contabilidad::ReprocesoContabilizacion.new
    # Las solicitudes sin documento persistido se presentan primero; la paginación
    # combina ambos conjuntos sin duplicar registros.
    cantidad_solicitudes = solicitudes.count
    offset = (pagina - 1) * por_pagina
    solicitudes_pagina = solicitudes.order(:fecha, :id).offset(offset).limit(por_pagina).map do |solicitud|
      { id: solicitud.id, clase: solicitud.tipo_origen == 'recibo' ? 'solicitud_recibo' : 'solicitud',
        evento_key: solicitud.tipo_origen == 'recibo' ? 'recibo_ingreso' : 'factura_venta', origen_type: 'SolicitudContablePendiente',
        origen_id: solicitud.id, fecha: solicitud.fecha, estado: solicitud.estado == 'resuelta' ? 'procesada' : 'fallida',
        intentos: solicitud.intentos_reproceso_contable.count, ultimo_error: solicitud.ultimo_error,
        puede_reprocesar: solicitud.estado == 'pendiente' && system_has_contabilidad == true,
        diagnostico: 'La operación original fue revertida; el reproceso vuelve a validar el documento completo.' }
    end
    eventos_offset = [offset - cantidad_solicitudes, 0].max
    disponibles = por_pagina - solicitudes_pagina.length
    if disponibles.positive?
      eventos = alcance.order(:fecha, :id).offset(eventos_offset).limit(disponibles).to_a
      facturas = CabeceraFactura.includes(:divisa).where(id: eventos.select { |e| e.origen_type == 'CabeceraFactura' }.map(&:origen_id)).index_by(&:id)
      items = eventos.map do |evento|
        diagnostico = servicio.diagnostico(evento, factura: evento.origen_type == 'CabeceraFactura' ? facturas[evento.origen_id] : nil)
        evento.slice(:id, :evento_key, :origen_type, :origen_id, :fecha, :estado, :intentos, :ultimo_error).merge(
          clase: 'evento', puede_reprocesar: diagnostico.nil? && system_has_contabilidad == true,
          diagnostico: diagnostico || (system_has_contabilidad == true ? nil : 'La contabilidad está deshabilitada.'))
      end
    else
      items = []
    end
    items = solicitudes_pagina + items
    render json: { data: { items: items, total_registros: total, total_paginas: (total.to_f / por_pagina).ceil }, msg: [] }
  end

  def reprocesar
    unless system_has_contabilidad == true
      return render json: { data: nil, msg: ['La contabilidad está deshabilitada.'] }, status: :unprocessable_entity
    end
    if params[:clase] == 'solicitud_recibo'
      recibo = Contabilidad::SolicitudesRecibosPendientes.new.reprocesar!(id: params[:id], actor: current_user)
      return render json: { data: { recibo_id: recibo.id }, msg: [] }
    end
    if params[:clase] == 'solicitud'
      factura = Contabilidad::SolicitudesContablesPendientes.new.reprocesar!(id: params[:id], actor: current_user)
      return render json: { data: { factura_id: factura.id }, msg: [] }
    end
    return render json: { data: nil, msg: ['Tipo de registro inválido.'] }, status: :unprocessable_entity if params[:clase].present? && params[:clase] != 'evento'
    asiento = Contabilidad::ReprocesoContabilizacion.new.ejecutar!(id: params[:id], actor: current_user)
    render json: { data: { asiento_id: asiento.id }, msg: [] }
  rescue Contabilidad::ReprocesoContabilizacion::Error, Contabilidad::SolicitudesContablesPendientes::Error,
    Contabilidad::SolicitudesRecibosPendientes::Error, ActiveRecord::RecordNotFound => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def autorizar!
    unless current_user
      return render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
    end
    accion = action_name == 'index' ? 'read_pendientes_contables' : 'reprocess_contabilizacion'
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'reportes_contables' }, acciones: { descripcion: accion }).exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para esta acción contable.'] }, status: :forbidden
  end
end
