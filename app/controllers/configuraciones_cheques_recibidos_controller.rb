class ConfiguracionesChequesRecibidosController < ApplicationController
  before_action :autorizar!

  def show
    fecha = Date.iso8601(params[:fecha].presence || Date.current.iso8601)
    render json: { data: datos(fecha), msg: [] }
  rescue ArgumentError
    render json: { data: nil, msg: ['Fecha inválida.'] }, status: :unprocessable_entity
  end

  def create
    attrs = params.require(:configuracion_cheques_recibidos).permit(:vigente_desde, :motivo, :cuenta_transitoria_id, :tratamiento_rechazo).to_h.symbolize_keys
    config = Contabilidad::ChequesRecibidos.publicar!(atributos: attrs, actor: current_user)
    render json: { data: datos(config.vigente_desde), msg: ['Configuración publicada.'] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::ChequesRecibidos::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def datos(fecha)
    ultima = ConfiguracionChequesRecibidos.order(version: :desc).first
    serializar = ->(c) { c && { id: c.id, version: c.version, vigente_desde: c.vigente_desde, motivo: c.motivo,
      cuenta_transitoria_id: c.cuenta_transitoria_id, tratamiento_rechazo: c.tratamiento_rechazo } }
    cuentas = CuentaContable.where(estado: true, tipo: 'R', origen: 'D', is_control: false).includes(:grupo_cuenta, :cuenta_control).order(:codigo).filter_map do |c|
      begin
        Contabilidad::ChequesRecibidos.cuenta_valida!(c.id)
        { id: c.id, label: "( #{c.codigo} ) - #{c.descripcion}" }
      rescue Contabilidad::ChequesRecibidos::Error
        nil
      end
    end
    { fecha: fecha.iso8601, configuracion: serializar.call(Contabilidad::ChequesRecibidos.vigente(fecha)),
      ultima_configuracion: serializar.call(ultima), capacidad_operativa: ConfiguracionChequesRecibidos.habilitada?,
      opciones: { cuentas_auxiliares: cuentas, tratamientos_rechazo: [{ value: 'revertir_cobro', label: 'Revertir cobro y depósito vinculado' }] } }
  end

  def autorizar!
    return render(json: { data: nil, msg: ['Inicie sesión.'] }, status: :unauthorized) unless current_user
    accion = action_name == 'create' ? 'create' : 'read_one'
    return if current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'configuracion_cheques_recibidos' }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['Permiso insuficiente.'] }, status: :forbidden
  end
end
