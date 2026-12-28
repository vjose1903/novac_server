class ConfiguracionesReconocimientoVentasConducesDiferidosElectronicasController < ConfiguracionesReconocimientoElectronicoController
  PERMISO = 'configuracion_reconocimiento_ventas_conduces_diferidos_electronicas'.freeze

  def index
    render json: { data: ConfiguracionReconocimientoElectronico.where(alcance: 'conduces_diferidos').order(version: :desc), msg: [] }
  end

  def create
    p = params.require(:configuracion_reconocimiento_venta_conduces_diferidos_electronica).permit(:vigente_desde, :reconocimiento, :fecha_contable, :inventario, :motivo)
    data = Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: p.to_h.symbolize_keys, actor: current_user, alcance: 'conduces_diferidos')
    render json: { data: data, msg: ['Configuración registrada.'] }, status: :created
  rescue Contabilidad::ReconocimientoVentaElectronica::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def pendientes
    scope = registros_conduces_diferidos.where(estado: 'pendiente')
    data = scope.order(:id).limit(100).includes(:cabecera_factura).map do |r|
      { id: r.id, cabecera_factura_id: r.cabecera_factura_id, numero_comprobante: r.cabecera_factura.numero_comprobante,
        fecha_contable: r.fecha_contable, estado: r.estado, fiscal_status: r.cabecera_factura.dgii_fiscal_status,
        ultimo_error: r.ultimo_error, created_at: r.created_at }
    end
    render json: { data: data, msg: [], total_registros: scope.count }
  end

  def reconsultar
    registros_conduces_diferidos.find(params[:id])
    super
  end

  private

  def registros_conduces_diferidos
    ReconocimientoVentaElectronica.joins(:configuracion_reconocimiento_electronico).where(configuraciones_reconocimiento_electronico: { alcance: 'conduces_diferidos' })
  end
end
