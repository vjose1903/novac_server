class RechazosChequesRecibidosController < ApplicationController
  before_action :autorizar!

  def show
    cheque = ChequeRecibido.find(params[:id])
    rechazo = RechazoChequeRecibido.find_by(cheque_recibido_id: cheque.id)
    liquidacion = LiquidacionDeposito.find_by(cheque_recibido_id: cheque.id)
    config = Contabilidad::ChequesRecibidos.vigente(Date.current)
    render json: { data: { cheque: Contabilidad::ChequesRecibidos.serializar(cheque), rechazo: serializar(rechazo),
      liquidacion_id: liquidacion&.id, liquidacion_revertida: liquidacion&.revertida?,
      tratamiento_rechazo: config&.tratamiento_rechazo,
      capacidad_operativa: ConfiguracionChequesRecibidos.habilitada? && system_has_contabilidad == true &&
        config&.tratamiento_rechazo == 'revertir_cobro' && rechazo.nil? && cheque.recibos_ingreso.estado? }, msg: [] }
  rescue ActiveRecord::RecordNotFound
    render json: { data: nil, msg: ['Cheque no encontrado.'] }, status: :not_found
  end

  def create
    attrs = params.require(:rechazo).permit(:fecha_efectiva, :motivo, :evidencia_bancaria, :request_key)
    rechazo = Contabilidad::RechazosChequesRecibidos.new.rechazar!(cheque_id: params[:id],
      fecha_efectiva: attrs[:fecha_efectiva], motivo: attrs[:motivo], evidencia_bancaria: attrs[:evidencia_bancaria],
      request_key: attrs[:request_key], actor: current_user)
    render json: { data: { rechazo: serializar(rechazo) }, msg: ['Rechazo registrado.'] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::RechazosChequesRecibidos::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def serializar(rechazo)
    rechazo && { id: rechazo.id, cheque_recibido_id: rechazo.cheque_recibido_id, fecha_efectiva: rechazo.fecha_efectiva,
      motivo: rechazo.motivo, evidencia_bancaria: rechazo.evidencia_bancaria,
      reversion_recibo_ingreso_id: rechazo.reversion_recibo_ingreso_id,
      reversion_liquidacion_deposito_id: rechazo.reversion_liquidacion_deposito_id }
  end

  def autorizar!
    return render(json: { data: nil, msg: ['Inicie sesión.'] }, status: :unauthorized) unless current_user
    permisos = current_user.get_permisos.map { |p| p['permiso'] }
    requeridos = ["cheque_recibido_#{action_name == 'create' ? 'rechazar' : 'read_one'}"]
    requeridos += %w[recibo_ingreso_revertir_recibo deposito_revertir_liquidacion] if action_name == 'create'
    return if (requeridos - permisos).empty?
    render json: { data: nil, msg: ['Permiso insuficiente para el rechazo.'] }, status: :forbidden
  end
end
