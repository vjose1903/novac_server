class RecepcionesComprasController < ApplicationController
  before_action :authorize_action!

  def index
    render json: { data: servicio.listar(suplidor_id: params[:suplidor_id], articulo_id: params[:articulo_id],
      disponibles: params[:disponibles] == 'true'), habilitado: RecepcionCompra.habilitada?, msg: [] }
  end

  def catalogos
    q = "%#{ActiveRecord::Base.sanitize_sql_like(params[:q].to_s.strip)}%"
    suplidores = Suplidor.where(estado: true).where('nombre ILIKE ?', q).order(:nombre).limit(50).pluck(:id, :nombre)
    articulos = Articulo.joins(:tipo_articulo).where(estado: true).where.not(tipo_articulos: { tipo: TipoArticuloType.servicio })
      .where('articulos.nombre ILIKE :q OR articulos.codigo ILIKE :q', q: q).order('articulos.nombre').limit(50).pluck('articulos.id', 'articulos.nombre', 'articulos.codigo')
    render json: { data: { suplidores: suplidores.map { |id, nombre| { id: id, nombre: nombre } },
      articulos: articulos.map { |id, nombre, codigo| { id: id, nombre: nombre, codigo: codigo } } }, msg: [] }
  end

  def create
    datos = params.require(:recepcion_compra).permit(:suplidor_id, :fecha_efectiva, :motivo, :request_key,
      detalles: %i[articulo_id cantidad_base costo_unitario_funcional]).to_h.deep_symbolize_keys
    recepcion = servicio.crear!(atributos: datos, actor: current_user)
    render json: { data: servicio.serializar(recepcion), msg: ['Recepción registrada y contabilizada.'] }, status: :created
  rescue ActionController::ParameterMissing, Inventario::RecepcionesCompra::Error => error
    render_error(error)
  end

  def reverse
    reversion = servicio.revertir!(recepcion: RecepcionCompra.find(params[:id]), atributos: datos_reversa, actor: current_user)
    render json: { data: { id: reversion.id }, msg: ['Recepción revertida.'] }
  rescue ActionController::ParameterMissing, ActiveRecord::RecordNotFound, Inventario::RecepcionesCompra::Error => error
    render_error(error)
  end

  def reverse_factura
    factura = CabeceraFactura.find(params[:cabecera_factura_id])
    reversion = servicio.revertir_factura!(factura: factura, atributos: datos_reversa, actor: current_user)
    render json: { data: { id: reversion.id }, msg: ['Factura revertida sin duplicar inventario.'] }
  rescue ActionController::ParameterMissing, ActiveRecord::RecordNotFound, Inventario::RecepcionesCompra::Error => error
    render_error(error)
  end

  private

  def authorize_action!
    unless current_user
      return render json: { data: nil, msg: ['Debe iniciar sesión.'] }, status: :unauthorized
    end
    accion = { 'index' => 'read_all', 'catalogos' => 'create', 'create' => 'create', 'reverse' => 'reverse', 'reverse_factura' => 'reverse' }.fetch(action_name)
    permisos = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
    autorizado = permisos.where(permisos: { descripcion: 'recepciones_compra' }, acciones: { descripcion: accion }).exists?
    if action_name == 'reverse_factura'
      autorizado &&= permisos.where(permisos: { descripcion: 'factura_compra' }, acciones: { descripcion: 'cancelar_factura' }).exists?
    end
    render json: { data: nil, msg: ['No tiene permiso para esta operación.'] }, status: :forbidden unless autorizado
  end

  def datos_reversa
    params.require(:reversion).permit(:fecha_efectiva, :motivo, :request_key).to_h.symbolize_keys
  end

  def servicio
    @servicio ||= Inventario::RecepcionesCompra.new
  end

  def render_error(error)
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end
end
