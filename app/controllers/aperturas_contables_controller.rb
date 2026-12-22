class AperturasContablesController < ApplicationController
  wrap_parameters false
  before_action :authorize_action!
  rescue_from ActiveRecord::RecordNotFound, with: :not_found
  rescue_from Contabilidad::AperturaContable::Error, Contabilidad::AperturaAuxiliares::Error,
    Contabilidad::ImportacionAperturaContable::Error, ActiveRecord::RecordInvalid,
    ActiveRecord::RecordNotUnique, PeriodoFiscal::PeriodoCerradoError, with: :invalid
  rescue_from ActionController::ParameterMissing, with: :invalid

  def index
    render json: { data: servicio.mostrar, msg: [] }
  end

  def candidatos
    datos = servicio.candidatos(periodo_id: params.require(:periodo_id))
    datos[:entidades] = {
      cxc: Cliente.where(estado: true).order(:nombre, :id).map { |e| { id: e.id, label: e.nombre_completo } },
      cxp: Suplidor.where(estado: true).order(:nombre, :id).map { |e| { id: e.id, label: e.nombre_completo } }
    }
    datos[:divisas] = Divisa.where(estado: true).order(:id).map { |d| { id: d.id, label: d.code.presence || d.simbolo || d.nombre, principal: d.is_principal } }
    render json: { data: datos, msg: [] }
  end

  def create
    datos = params.require(:apertura_contable).permit(:periodo_id, :request_key, asiento_ids: [], documentos: %i[
      detalle_asiento_contable_id tipo entidad_type entidad_id numero_documento fecha_documento fecha_vencimiento
      divisa_id divisa_funcional_id fecha_tasa importe_divisa tasa_aplicada importe_funcional
    ])
    apertura = servicio.crear!(periodo_id: datos[:periodo_id], asiento_ids: datos[:asiento_ids],
      request_key: datos[:request_key], actor: current_user, documentos: datos[:documentos] || [])
    render json: { data: servicio.serializar(apertura), msg: ['Borrador de apertura capturado.'] }, status: :created
  end

  def previsualizar_importacion
    datos = params.require(:importacion).permit(:periodo_id, :fecha_asiento, :archivo_base64)
    data = Contabilidad::ImportacionAperturaContable.new.previsualizar!(periodo_id: datos[:periodo_id],
      fecha_asiento: datos[:fecha_asiento], archivo_base64: datos[:archivo_base64])
    render json: { data: data, msg: [] }
  end

  def importar
    datos = params.require(:importacion).permit(:periodo_id, :fecha_asiento, :archivo_base64, :lote)
    apertura = Contabilidad::ImportacionAperturaContable.new.importar!(periodo_id: datos[:periodo_id],
      fecha_asiento: datos[:fecha_asiento], archivo_base64: datos[:archivo_base64], lote: datos[:lote], actor: current_user)
    render json: { data: servicio.serializar(apertura), msg: ['Borrador de apertura importado.'] }, status: :created
  end

  def archivo_importado
    importacion = AperturaImportacionContable.find_by!(apertura_contable_id: params[:id])
    response.headers['X-Content-Type-Options'] = 'nosniff'
    response.headers['Content-Security-Policy'] = "default-src 'none'; sandbox"
    send_data importacion.archivo, type: 'application/octet-stream', disposition: 'attachment',
      filename: "apertura-#{importacion.id}.csv"
  end

  def approve
    datos = params.require(:apertura_contable).permit(:request_key)
    apertura = servicio.aprobar!(apertura_id: params[:id], request_key: datos[:request_key], actor: current_user)
    render json: { data: servicio.serializar(apertura), msg: ['Apertura aprobada.'] }
  end

  def discard
    datos = params.require(:apertura_contable).permit(:request_key, :motivo)
    apertura = servicio.descartar!(apertura_id: params[:id], request_key: datos[:request_key], motivo: datos[:motivo], actor: current_user)
    render json: { data: servicio.serializar(apertura), msg: ['Borrador descartado.'] }
  end

  private

  def servicio
    @servicio ||= Contabilidad::AperturaContable.new
  end

  def authorize_action!
    accion = { 'index' => 'read_all', 'candidatos' => 'read_candidates', 'create' => 'create',
      'approve' => 'approve', 'discard' => 'discard', 'previsualizar_importacion' => 'create',
      'importar' => 'create', 'archivo_importado' => 'read_all' }.fetch(action_name)
    unless current_user
      render json: { data: nil, msg: ['Inicie sesión para realizar esta acción.'] }, status: :unauthorized
      return
    end
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'apertura_contable' }, acciones: { descripcion: accion }).exists?
    if autorizado && %w[previsualizar_importacion importar].include?(action_name)
      autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'cabeza_asiento_contable' }, acciones: { descripcion: 'create' }).exists?
    end
    render json: { data: nil, msg: ['No tiene permiso para administrar aperturas contables o crear asientos.'] }, status: :forbidden unless autorizado
  end

  def not_found(error)
    render json: { data: nil, msg: [error.message] }, status: :not_found
  end

  def invalid(error)
    mensajes = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
    render json: { data: nil, msg: mensajes }, status: :unprocessable_entity
  end
end
