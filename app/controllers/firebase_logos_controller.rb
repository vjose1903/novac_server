class FirebaseLogosController < ApplicationController
  skip_around_action :encarsular_variables
  before_action :set_user_by_token
  before_action :require_authenticated_user
  skip_before_action :validateUserIsLogging!, only: :create_prelogin, raise: false
  skip_before_action :set_user_by_token, :require_authenticated_user, only: :create_prelogin

  def create
    FirebaseConfigurationService.new.authorize_prelogin!(empresa_id: params.require(:empresa_id).to_s, config_password: params[:config_password].to_s)
    paths = upload_logos
    render json: { data: paths }, status: :ok
  rescue ActionController::ParameterMissing, ArgumentError => e
    render json: { msg: e.message }, status: :unprocessable_entity
  rescue StandardError => e
    Rails.logger.error("Firebase logos: #{e.full_message}")
    render json: { msg: 'No se pudieron guardar los logos.' }, status: :bad_gateway
  end

  def create_prelogin
    empresa_id = params.require(:empresa_id).to_s
    FirebaseConfigurationService.new.authorize_prelogin!(
      empresa_id: empresa_id,
      config_password: params[:config_password].to_s
    )

    render json: { data: upload_logos }, status: :ok
  rescue ActionController::ParameterMissing, ArgumentError => e
    render json: { msg: e.message }, status: :unprocessable_entity
  rescue StandardError => e
    Rails.logger.error("Firebase logos prelogin: #{e.full_message}")
    render json: { msg: 'No se pudieron guardar los logos.' }, status: :bad_gateway
  end

  private

  def upload_logos
    empresa_id = params.require(:empresa_id).to_s
    logos = params.require(:logos)
    raise ArgumentError, 'Los logos deben enviarse como un objeto.' unless logos.is_a?(ActionController::Parameters)

    service = FirebaseStorageLogoService.new
    uploads = FirebaseStorageLogoService::ALLOWED_KEYS.filter_map do |key|
      value = logos[key]
      next if value.nil? || value == ''

      [key, service.prepare(value)]
    end

    uploads.to_h do |key, upload|
      ["#{key}_path", service.upload(empresa_id: empresa_id, key: key, upload: upload)]
    end
  end

  def require_authenticated_user
    return if @resource.present?

    render json: { msg: 'Para realizar esta acción debe iniciar sesión.', action: 'close_session' }, status: :unauthorized
  end
end
