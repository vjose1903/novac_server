class ConfiguracionesReconocimientoVentasContadoElectronicasController < ConfiguracionesReconocimientoElectronicoController
  PERMISO = 'configuracion_reconocimiento_ventas_contado_electronicas'.freeze
  rescue_from Contabilidad::ReconocimientoVentaElectronica::Error do |error|
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def index
    render json: { data: ConfiguracionReconocimientoElectronico.where(alcance: alcance_contado).order(version: :desc), msg: [] }
  end

  def create
    p = params.require(:configuracion_reconocimiento_venta_contado_electronica).permit(:vigente_desde, :reconocimiento, :fecha_contable, :inventario, :pago, :motivo)
    data = Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: p.to_h.symbolize_keys, actor: current_user, alcance: alcance_contado)
    render json: { data: data, msg: ['Configuración registrada.'] }, status: :created
  rescue Contabilidad::ReconocimientoVentaElectronica::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def pendientes
    scope = registros_contado.where(estado: 'pendiente')
    data = scope.order(:id).limit(100).includes(:cabecera_factura).map do |r|
      { id: r.id, cabecera_factura_id: r.cabecera_factura_id, numero_comprobante: r.cabecera_factura.numero_comprobante,
        fecha_contable: r.fecha_contable, estado: r.estado, fiscal_status: r.cabecera_factura.dgii_fiscal_status,
        ultimo_error: r.ultimo_error, created_at: r.created_at }
    end
    render json: { data: data, msg: [], total_registros: scope.count }
  end

  def reconsultar
    registros_contado.find(params[:id])
    super
  end

  private

  def registros_contado
    ReconocimientoVentaElectronica.joins(:configuracion_reconocimiento_electronico).where(configuraciones_reconocimiento_electronico: { alcance: alcance_contado })
  end

  def alcance_contado
    alcance = params[:alcance].presence || 'contado'
    raise Contabilidad::ReconocimientoVentaElectronica::Error, 'Alcance de contado inválido.' unless
      %w[contado contado_mixto_local contado_tarjeta_local contado_efectivo_tarjeta_local].include?(alcance)
    alcance
  end
end
