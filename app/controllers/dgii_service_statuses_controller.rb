class DgiiServiceStatusesController < ApplicationController
  rescue_from DgiiServiceStatusService::UpstreamError do |error|
    status = error.is_a?(DgiiServiceStatusService::MissingApiKey) ? :service_unavailable : :bad_gateway
    Rails.logger.warn("DGII service status: #{error.message}")
    render json: { msg: "No se pudo obtener el estatus de los servicios DGII." }, status: status
  end

  def index
    render_data(DgiiServiceStatus.normalize_services(DgiiServiceStatusService.new.obtener_estatus))
  end

  def maintenance_windows
    render_data(DgiiServiceStatusService.new.obtener_ventanas_mantenimiento)
  end

  def environment
    ambiente = Rails.env.production? ? 2 : params.require(:ambiente)
    render_data(DgiiServiceStatusService.new.verificar_estado(ambiente: ambiente))
  rescue ActionController::ParameterMissing, ArgumentError => error
    render json: { msg: error.message }, status: :unprocessable_entity
  end

  def socket_ticket
    return render json: { msg: "Para suscribirse al estatus DGII debe iniciar sesión." }, status: :unauthorized unless current_user

    ticket = Rails.application.message_verifier("dgii_service_status_socket").generate(
      current_user.id.to_s,
      expires_in: 1.minute,
      purpose: "dgii_service_status_socket"
    )
    render json: { data: { ticket: ticket, expires_in: 60 } }, status: :ok
  end

  private

  def render_data(data)
    render json: { data: data }, status: :ok
  end
end
