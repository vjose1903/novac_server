class ApplicationController < ActionController::API
  include DeviseTokenAuth::Concerns::SetUserByToken

  # protect_from_forgery with: :exception
  before_action :configure_permitted_parameters, if: :devise_controller?

  if ENV["RAILS_ENV"] != "development"
    before_action :validateUserIsLogging!
  end

  before_action :require_server_configuration!
  around_action :encarsular_variables

  before_action :log_controller_and_action
  def log_controller_and_action
    controller_name = params[:controller]
    action_name = params[:action]

    puts "Controller: #{controller_name}, Action: #{action_name}".yellow
  end
  def validateUserIsLogging!
    unless user_signed_in?
      render json: { msg: "Para realizar esta accion debe de iniciar sesión.", action: "close_session" }, status: HTTP_STATUS_CODE[:unauthorized] unless params["controller"] == "devise_token_auth/sessions"
    end
  end

  def encarsular_variables
    Thread.current[:current_user]       = current_user
    Thread.current[:has_contabilidad]   = ConfiguracionSistema.current&.has_contabilidad
    begin
      yield
    ensure
      Thread.current[:current_user]     = nil
      Thread.current[:has_contabilidad] = nil
    end
  end

  def require_server_configuration!
    setting = ConfiguracionSistema.current
    return if setting && [true, false].include?(setting.has_contabilidad)
    return if %w[firebase_configuration firebase_logos].include?(params[:controller])
    return if params[:controller] == 'devise_token_auth/sessions' && %w[create destroy].include?(params[:action])

    render json: {
      msg: 'La configuración de la empresa aún no se ha sincronizado con el servidor.',
      code: 'SYSTEM_CONFIGURATION_REQUIRED'
    }, status: :service_unavailable
  end

  def testFunction

    res = Response.new
    begin
      fecha = Date.parse(params[:fecha].presence || Date.current.to_s)
    rescue ArgumentError, TypeError
      res.set_status(HTTP_STATUS_CODE[:bad_request])
      res.add_msg('La fecha indicada no tiene un formato válido.')
      return res.send_response self
    end

    ventas_contado_total_facturado_ = CabeceraFactura
      .where(fecha_equivalente: fecha.beginning_of_day..fecha.end_of_day,
             fecha_completada: fecha.beginning_of_day..fecha.end_of_day,
             tipo: 'venta', condicion: 'contado')
      .sum(:total_factura)
    # factura = CabeceraFactura.find_by_id(55723)
    # factura = CabeceraFactura.find_by_id(55736)
    # ncf_modificado = factura.ncf_modificado
    #
    # puts "ncf_modificado ".red + " #{ncf_modificado}"
    # user_id                  = get_current_user[:id]
    # result = Permiso.verificateUserPermiso(user_id, 'pre_venta')
    # result = Permiso.verificateUserPermiso(user_id, 'articulo')
    # result = Permiso.verificateUserPermiso(user_id, 'marca')

    # res = result
    # certification_params = { TipoeCF: 34, numero_comprobante: 'E340000010001' }.with_indifferent_access
    # document      = Nota.find_by_id(52)

    # certification_params = { TipoeCF: 32, numero_comprobante: 'E320000010002' }.with_indifferent_access
    # document        = CabeceraFactura.find_by_id(955)

    # document_parsed = DGII_MANAGER.send(document, certification_params)
    #
    # res = document_parsed
    res.set_data(ventas_contado_total_facturado_)

    res.send_response self

  end

  def testFunction_
    res = Response.new

    res.send_response self
  end

  # ============================================================================================
  # GET PERSONAS OF DOCUMENTO
  # ============================================================================================
  def getPersonasOfDocumento()
    res = Response.new
    filter_key = params["filter_key"]
    filter_value = params["filter_value"]

    documentos = DocumentoDeIdentidad.where("documento = ?", filter_value)
    res.set_data(documentos, { persona: true }, DocumentoDeIdentidad.models_includes_for({ persona: true }))
    return res.send_response self
  end

  protected

  # DeviseTokenAuth's SetUserByToken concern uses this mapping when a
  # controller is not one of the generated Devise controllers.
  def resource_name
    :user
  end

  def configure_permitted_parameters
    permits = [:id, :nombre, :usuario, :estado, :cedula, :apellido, :sexo, :fotoPerfil, :fotoPerfil_cache, :telefono, :email, :fecha_nacimiento, :role, :password,
               :password_confirmation,
               imagen_attributes: [:file_name, :base_64, :path],
               documentos_de_identidad_attributes: [:user_id, :descripcion, :documento, :principal]]

    devise_parameter_sanitizer.permit(:sign_up, keys: permits)

    devise_parameter_sanitizer.permit(:sessions, keys: permits)

    devise_parameter_sanitizer.permit(:sign_in, keys: permits)

    devise_parameter_sanitizer.permit(:account_update, keys: permits)
  end


end
