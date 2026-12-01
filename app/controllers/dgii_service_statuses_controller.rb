class DgiiServiceStatusesController < ApplicationController
  def index
    render_data(DgiiServiceStatusService.new.obtener_estatus)
  end

  def maintenance_windows
    render_data(DgiiServiceStatusService.new.obtener_ventanas_mantenimiento)
  end

  def environment
    render_data(DgiiServiceStatusService.new.verificar_estado(ambiente: params.require(:ambiente)))
  rescue ActionController::ParameterMissing, ArgumentError => error
    render json: { msg: error.message }, status: :unprocessable_entity
  end

  private

  def render_data(data)
    render json: { data: data }, status: :ok
  rescue DgiiServiceStatusService::MissingApiKey => error
    render json: { msg: error.message }, status: :service_unavailable
  rescue DgiiServiceStatusService::UpstreamError => error
    Rails.logger.warn("DGII service status: #{error.message}")
    render json: { msg: "No se pudo obtener el estatus de los servicios DGII." }, status: :bad_gateway
  end
end
