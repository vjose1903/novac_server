class DeclaracionesFiscalesController < ApplicationController
  include FiscalApi
  PERMISO = 'declaracion_fiscal'.freeze
  ACCIONES = { 'index' => 'read_all', 'show' => 'read_one', 'create' => 'create', 'exportar' => 'export',
    'registrar_presentacion' => 'presentar', 'acuse' => 'acuse', 'archivo_presentado' => 'export' }.freeze

  def index
    scope = DeclaracionFiscal.order(id: :desc)
    scope = scope.where(periodo_fiscal_id: params[:periodo_fiscal_id]) if params[:periodo_fiscal_id].present?
    render json: { data: scope.limit(500).map { |d| resumen(d) }, msg: [] }
  end

  def show
    d = DeclaracionFiscal.find(params[:id])
    render json: { data: d.as_json.merge('vigente' => declaracion_fiscal.vigente?(d),
      'presentaciones' => presentaciones(d), 'archivos_historicos' => archivos_historicos(d)), msg: [] }
  end

  def create
    p = params.require(:declaracion_fiscal).permit(:periodo_fiscal_id, :mes)
    d = declaracion_fiscal.crear!(periodo_fiscal_id: p[:periodo_fiscal_id], mes: p[:mes], actor: current_user)
    render json: { data: resumen(d), msg: ['Declaración fiscal guardada.'] }, status: :created
  end

  def exportar
    d = DeclaracionFiscal.find(params[:id])
    contenido, nombre = declaracion_fiscal.exportar!(declaracion: d, formato: params.require(:formato).to_s)
    send_data contenido, filename: nombre, type: 'text/plain; charset=utf-8', disposition: 'attachment'
  end

  def registrar_presentacion
    d = DeclaracionFiscal.find(params[:id])
    p = params.require(:presentacion).permit(:formato, :fecha_presentacion, :referencia, :huella_archivo, :acuse_base64)
    registro = Contabilidad::Fiscal::Presentacion.new.registrar!(declaracion: d, formato: p[:formato].to_s,
      fecha: p[:fecha_presentacion], referencia: p[:referencia], huella_archivo: p[:huella_archivo],
      acuse_base64: p[:acuse_base64], actor: current_user)
    render json: { data: resumen_presentacion(registro), msg: ['Presentación externa registrada.'] }, status: :created
  end

  def acuse
    d = DeclaracionFiscal.find(params[:id])
    registro = PresentacionFiscal.find_by!(declaracion_fiscal_id: d.id, formato: params.require(:formato))
    response.headers['X-Content-Type-Options'] = 'nosniff'
    response.headers['Content-Security-Policy'] = "default-src 'none'; sandbox"
    response.headers['Cache-Control'] = 'private, no-store'
    send_data registro.acuse_pdf, filename: "acuse_#{d.id}_#{registro.formato}.pdf", type: 'application/pdf', disposition: 'attachment'
  end

  def archivo_presentado
    d = DeclaracionFiscal.find(params[:id])
    registro = PresentacionFiscal.find_by!(declaracion_fiscal_id: d.id, formato: params.require(:formato))
    send_data registro.archivo, filename: "declaracion_#{d.id}_#{registro.formato}.txt", type: 'text/plain; charset=utf-8', disposition: 'attachment'
  end

  private

  def resumen(d)
    d.as_json.except('snapshot').merge('vigente' => declaracion_fiscal.vigente?(d), 'presentaciones' => presentaciones(d))
  end

  def presentaciones(d)
    PresentacionFiscal.select(:id, :declaracion_fiscal_id, :actor_id, :formato, :fecha_presentacion, :referencia,
      :huella_declaracion, :huella_archivo, :huella_acuse, :created_at).where(declaracion_fiscal_id: d.id).order(:formato)
      .map { |p| resumen_presentacion(p) }
  end

  def resumen_presentacion(p)
    p.attributes.except('archivo', 'acuse_pdf')
  end

  def archivos_historicos(d)
    %w[606 607].each_with_object({}) do |formato, archivos|
      contenido, nombre = declaracion_fiscal.archivo_historico!(declaracion: d, formato: formato)
      archivos[formato] = { nombre: nombre, huella: Digest::SHA256.hexdigest(contenido) }
    rescue Contabilidad::Fiscal::Error
      next # El formato no aplica o no tiene filas exportables.
    end
  end
end
