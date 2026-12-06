class PlantillasAsientosAutomaticosController < ApplicationController
  before_action :authorize_template_action!
  before_action :set_plantilla, only: %i[show update publish archive new_version preview]

  def index
    plantillas = PlantillaAsientoAutomatico.includes(:lineas_plantillas_asientos_automaticos)
      .order(:key, version: :desc)
    plantillas = plantillas.where(key: params[:key]) if params[:key].present?
    render json: { data: plantillas.map { |plantilla| serializar(plantilla) }, msg: [] }, status: :ok
  end

  def show
    render json: { data: serializar(@plantilla), msg: [] }, status: :ok
  end

  def create
    plantilla = servicio.crear!(atributos: atributos_permitidos, lineas: lineas_permitidas)
    render json: { data: serializar(plantilla), msg: ['Borrador de plantilla creado correctamente.'] }, status: :created
  rescue ActiveRecord::RecordInvalid, Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion => error
    render_error(error)
  end

  def ensure_drafts
    resultado = servicio.preparar_borradores_faltantes!
    creados = resultado.fetch(:plantillas).count { |plantilla| plantilla[:estado] == 'creado' }
    mensaje = creados.positive? ? 'Se prepararon los borradores de asientos faltantes.' : 'Los borradores existentes se conservaron; no había plantillas faltantes.'
    render json: { data: resultado, msg: [mensaje] }, status: creados.positive? ? :created : :ok
  rescue ActiveRecord::RecordInvalid, Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion => error
    render_error(error)
  end

  def update
    plantilla = servicio.actualizar!(plantilla: @plantilla, atributos: atributos_permitidos, lineas: lineas_permitidas)
    render json: { data: serializar(plantilla), msg: ['Borrador de plantilla actualizado correctamente.'] }, status: :ok
  rescue ActiveRecord::RecordInvalid, Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion => error
    render_error(error)
  end

  def publish
    plantilla = servicio.publicar!(plantilla: @plantilla)
    render json: { data: serializar(plantilla), msg: ['Plantilla publicada correctamente.'] }, status: :ok
  rescue ActiveRecord::RecordInvalid, Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
    Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion => error
    render_error(error)
  end

  def archive
    plantilla = servicio.archivar!(plantilla: @plantilla)
    render json: { data: serializar(plantilla), msg: ['Plantilla archivada correctamente.'] }, status: :ok
  rescue ActiveRecord::RecordInvalid, Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion => error
    render_error(error)
  end

  def new_version
    plantilla = servicio.crear_version!(plantilla: @plantilla, vigente_desde: params.require(:vigente_desde))
    render json: { data: serializar(plantilla), msg: ['Borrador de nueva versión creado correctamente.'] }, status: :created
  rescue ActionController::ParameterMissing, ActiveRecord::RecordInvalid,
    Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion => error
    render_error(error)
  end

  def preview
    if @plantilla.key == 'pago_suplidor_fx'
      return render json: { data: nil, msg: ['La plantilla de pago FX no se puede previsualizar hasta implementar writer, snapshots, reversa y gate.'] }, status: :unprocessable_entity
    end
    body = preview_body_params
    if body[:recibos_ingreso_id].present?
      recibo = RecibosIngreso.includes(:cliente, :tipo_factura, :metodos_de_pago, detalle_recibos: :cabecera_factura)
        .find_by(id: body.fetch(:recibos_ingreso_id))
      return render_recibo_no_disponible unless recibo
      return render_recibo_no_disponible unless usuario_autorizado?('recibo_ingreso', 'read_one')

      return render json: { data: previsualizador.previsualizar_recibo(plantilla: @plantilla, recibo: recibo), msg: [] }, status: :ok
    end

    factura = CabeceraFactura.includes(:tipo_factura, :cliente, :suplidor, :detalle_facturas).find_by(id: body.fetch(:cabecera_factura_id))
    return render_factura_no_disponible unless factura

    permiso_factura = case factura.tipo.to_s.downcase
    when 'venta' then 'factura_venta'
    when 'compra' then 'factura_compra'
    end
    unless permiso_factura && usuario_autorizado?(permiso_factura, 'read_one')
      return render_factura_no_disponible
    end

    evento_key = previsualizador.evento_key_para!(factura)
    opciones = if @plantilla.key == 'factura_venta_costo_ventas'
      return render_factura_no_disponible unless %w[factura_venta_credito factura_venta_contado].include?(evento_key)
      {
        evento_key_override: @plantilla.key,
        importes_por_detalle: Inventario::SalidaValorizada.importes_por_detalle!(factura: factura)
      }
    elsif Inventario::FuenteAsientoInventarioCompra::EVENTOS_COMPRA.include?(evento_key) &&
        Inventario::FuenteAsientoInventarioCompra.rol_configurado?(@plantilla)
      {
        importes_por_detalle: Inventario::FuenteAsientoInventarioCompra.importes_por_detalle!(
          factura: factura,
          detalles: factura.detalle_facturas.includes(:articulo).to_a
        )
      }
    else
      {}
    end
    render json: { data: previsualizador.previsualizar(plantilla: @plantilla, factura: factura, **opciones), msg: [] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
    Contabilidad::AsientosAutomaticos::CuentaNoResueltaError, Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
    Inventario::SalidaValorizada::Error, Inventario::FuenteAsientoInventarioCompra::Error => error
    render_error(error)
  end

  private

  def authorize_template_action!
    accion = {
      'index' => 'read_all', 'show' => 'read_one', 'create' => 'create', 'update' => 'update',
      'publish' => 'publish', 'archive' => 'archive', 'new_version' => 'version', 'preview' => 'preview',
      'ensure_drafts' => 'create'
    }.fetch(action_name)

    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    return if usuario_autorizado?('asiento_automatico', accion)

    render json: { data: nil, msg: ['No tiene permiso para realizar esta acción.'] }, status: :forbidden
  end

  def usuario_autorizado?(permiso, accion)
    return false unless current_user

    current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: permiso }, acciones: { descripcion: accion })
      .exists?
  end

  def render_factura_no_disponible
    render json: { data: nil, msg: ['No se encontró la factura solicitada.'] }, status: :not_found
  end

  def render_recibo_no_disponible
    render json: { data: nil, msg: ['No se encontró el recibo solicitado.'] }, status: :not_found
  end

  def preview_body_params
    body_keys = request.request_parameters.keys.map(&:to_s)
    query_keys = request.query_parameters.keys.map(&:to_s)
    allowed = %w[cabecera_factura_id recibos_ingreso_id]
    extras = (body_keys - allowed) + query_keys
    raise ActionController::ParameterMissing, 'Solo se permite enviar cabecera_factura_id o recibos_ingreso_id.' if extras.any?

    params.permit(*allowed).tap do |permitidos|
      factura_id = permitidos[:cabecera_factura_id]
      recibo_id = permitidos[:recibos_ingreso_id]
      if factura_id.blank? == recibo_id.blank?
        raise ActionController::ParameterMissing, 'Debe enviar exactamente un ID de factura o recibo.'
      end
    end
  end

  def set_plantilla
    @plantilla = PlantillaAsientoAutomatico.includes(:lineas_plantillas_asientos_automaticos).find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { data: nil, msg: ['No se encontró la plantilla de asiento automático.'] }, status: :not_found
  end

  def atributos_permitidos
    plantilla_params.except(:lineas).to_h
  end

  def lineas_permitidas
    plantilla_params[:lineas]&.map(&:to_h)
  end

  def plantilla_params
    params.require(:plantilla_asiento_automatico).permit(
      :key, :nombre, :descripcion, :vigente_desde, :vigente_hasta,
      lineas: %i[orden concepto lado importe_key ambito omitir_si_cero selector_tipo selector_entidad selector_key cuenta_contable_id configuracion_entidad_cuenta_id]
    )
  end

  def serializar(plantilla)
    {
      id: plantilla.id,
      key: plantilla.key,
      nombre: plantilla.nombre,
      descripcion: plantilla.descripcion,
      version: plantilla.version,
      vigente_desde: plantilla.vigente_desde,
      vigente_hasta: plantilla.vigente_hasta,
      estado: plantilla.estado,
      publicada_at: plantilla.publicada_at,
      lineas: plantilla.lineas_plantillas_asientos_automaticos.map do |linea|
        linea.attributes.slice(
          'id', 'orden', 'concepto', 'lado', 'importe_key', 'ambito', 'omitir_si_cero', 'selector_tipo', 'selector_entidad',
          'selector_key', 'cuenta_contable_id', 'configuracion_entidad_cuenta_id'
        )
      end
    }
  end

  def servicio
    @servicio ||= Contabilidad::PlantillasAsientosAutomaticos.new
  end

  def previsualizador
    @previsualizador ||= Contabilidad::AsientosAutomaticos::Previsualizador.new
  end

  def render_error(error)
    mensajes = if error.is_a?(ActiveRecord::RecordInvalid)
      error.record.errors.full_messages
    elsif error.respond_to?(:errores) && error.errores.present?
      Array(error.errores)
    elsif error.respond_to?(:errors) && error.errors.present?
      Array(error.errors)
    else
      [error.message]
    end
    render json: { data: nil, msg: mensajes }, status: :unprocessable_entity
  end
end
