class PlantillasAsientosAutomaticosController < ApplicationController
  before_action :authorize_template_action!
  before_action :set_plantilla, only: %i[show update publish archive new_version]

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

  private

  def authorize_template_action!
    accion = {
      'index' => 'read_all', 'show' => 'read_one', 'create' => 'create', 'update' => 'update',
      'publish' => 'publish', 'archive' => 'archive', 'new_version' => 'version'
    }.fetch(action_name)

    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'asiento_automatico' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para realizar esta acción.'] }, status: :forbidden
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
