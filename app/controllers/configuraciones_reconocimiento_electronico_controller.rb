class ConfiguracionesReconocimientoElectronicoController < ApplicationController
  include FiscalApi
  PERMISO = 'configuracion_reconocimiento_electronico'.freeze
  ACCIONES = { 'index' => 'read_all', 'pendientes' => 'read_all', 'create' => 'create', 'reconsultar' => 'create' }.freeze

  def index
    render json: { data: ConfiguracionReconocimientoElectronico.where(alcance: 'credito').order(version: :desc), msg: [] }
  end

  def pendientes
    registros = registros_credito.where(estado: 'pendiente').order(:id)
      .limit(100).includes(:cabecera_factura)
    data = registros.map do |r|
      factura = r.cabecera_factura
      { id: r.id, cabecera_factura_id: factura.id, numero_comprobante: factura.numero_comprobante,
        fecha_contable: r.fecha_contable, estado: r.estado, fiscal_status: factura.dgii_fiscal_status,
        ultimo_error: r.ultimo_error, created_at: r.created_at }
    end
    render json: { data: data, msg: [], total_registros: registros_credito.where(estado: 'pendiente').count }
  end

  def reconsultar
    registros_credito.find(params[:id]) if instance_of?(ConfiguracionesReconocimientoElectronicoController)
    evidencia = Contabilidad::ReconocimientoVentaElectronica.reconsultar!(id: params[:id], clave: params[:clave],
      motivo: params[:motivo], actor: current_user)
    render json: { data: { id: evidencia.id, reconocimiento_id: evidencia.reconocimiento_venta_electronica_id,
      estado: 'consulta_encolada' }, msg: ['Reconsulta fiscal encolada sin retransmisión.'] }
  rescue Contabilidad::ReconocimientoVentaElectronica::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def create
    p = params.require(:configuracion_reconocimiento_electronico).permit(:vigente_desde, :reconocimiento, :fecha_contable, :inventario, :motivo)
    data = Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: p.to_h.symbolize_keys, actor: current_user)
    render json: { data: data, msg: ['Configuración de reconocimiento registrada.'] }, status: :created
  rescue Contabilidad::ReconocimientoVentaElectronica::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def registros_credito
    ReconocimientoVentaElectronica.joins(:configuracion_reconocimiento_electronico)
      .where(configuraciones_reconocimiento_electronico: { alcance: 'credito' })
  end
end
