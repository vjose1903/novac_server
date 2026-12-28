class ConfiguracionesReconocimientoNotasDebitoController < ApplicationController
  include FiscalApi
  PERMISO = 'configuracion_reconocimiento_notas_debito'.freeze
  ACCIONES = { 'index' => 'read_all', 'pendientes' => 'read_all', 'create' => 'create', 'reconsultar' => 'create' }.freeze

  def index
    render json: { data: ConfiguracionReconocimientoNotaCredito.where(alcance: 'debito').order(version: :desc), msg: [] }
  end

  def create
    p = params.require(:configuracion_reconocimiento_nota_debito).permit(:vigente_desde, :reconocimiento, :fecha_contable, :inventario, :motivo)
    data = servicio.configurar!(atributos: p.to_h.symbolize_keys, actor: current_user, alcance: 'debito')
    render json: { data: data, msg: ['Configuración de notas registrada.'] }, status: :created
  rescue Contabilidad::ReconocimientoNotaCreditoElectronicaLocal::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def pendientes
    scope = reservas.where(estado: 'pendiente')
    data = scope.order(:id).limit(100).includes(:nota).map do |r|
      { id: r.id, nota_id: r.nota_id, cabecera_factura_id: r.cabecera_factura_id, numero_comprobante: r.nota.numero_comprobante,
        fecha_contable: r.fecha_contable, estado: r.estado, fiscal_status: r.nota.dgii_fiscal_status, created_at: r.created_at }
    end
    render json: { data: data, msg: [], total_registros: scope.count }
  end

  def reconsultar
    reservas.find(params[:id])
    r = servicio.reconsultar!(id: params[:id], clave: params[:clave], motivo: params[:motivo], actor: current_user)
    render json: { data: { id: r.id, reserva_id: r.reserva_nota_credito_electronica_local_id, estado: 'consulta_encolada' }, msg: [] }
  rescue Contabilidad::ReconocimientoNotaCreditoElectronicaLocal::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def servicio
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal
  end

  def reservas
    ReservaNotaCreditoElectronicaLocal.joins(:configuracion_reconocimiento_nota_credito)
      .where(configuraciones_reconocimiento_notas_credito: { alcance: 'debito' })
  end
end
