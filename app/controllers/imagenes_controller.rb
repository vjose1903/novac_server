class ImagenesController < ApplicationController
  # Las etiquetas <img> del front no pueden enviar los headers de autenticación.
  skip_before_action :validateUserIsLogging!, only: :file, raise: false
  before_action :set_imagen, only: [:show, :update, :destroy]
  before_action :set_file_image, only: :file
  before_action :validate_file_access!, only: :file

  # GET /imagenes
  def index
    return Response.new(params, nil, Imagen.all.order('id ASC'), nil, {all: true}).send_response self
    render json: @imagenes
  end

  # GET /imagenes/1
  def show
    render json: @imagen
  end

  # Serve the persisted file first and use the database copy as a fallback.
  def file
    imagen = @file_image
    return head :not_found unless imagen

    public_cache = imagen.origen_img_type != 'Cliente'
    file_path = File.join(IMAGES_PATH, imagen.file_name)
    return send_file file_path, type: image_content_type(imagen.file_name), disposition: 'inline' if public_cache && File.file?(file_path)

    if imagen.base_64.present?
      content_type, encoded_data = imagen.base_64.split(',', 2)
      return head :unprocessable_entity unless encoded_data.present?

      mime_type = content_type.to_s.delete_prefix('data:').split(';').first
      enqueue_file_restore(imagen) if public_cache
      return send_data Base64.decode64(encoded_data), type: mime_type.presence || image_content_type(imagen.file_name), disposition: 'inline'
    end

    head :not_found
  end

  # POST /imagenes
  def create
    att = imagen_params

    path = Imagen.saveFileInThisServer(att[:file_name], att[:base_64])
    att["path"] = path if Imagen.column_names.include?("path")
    att.delete("path") unless Imagen.column_names.include?("path")
    @imagen = Imagen.new(att)

    if @imagen.save
      render json: @imagen, status: :created, location: @imagen
    else
      render json: @imagen.errors, status: :unprocessable_entity
    end
  end

  # PATCH/PUT /imagenes/1
  def update
    if @imagen.update(imagen_params)
      render json: @imagen
    else
      render json: @imagen.errors, status: :unprocessable_entity
    end
  end

  # DELETE /imagenes/1
  def destroy
    resultado = borrar_entidad(@imagen)
    resultado.send_response self
  end

  private
  def set_imagen
		respuesta = set_entidad(Imagen, params)
    @imagen   = respuesta.get_data

    return respuesta.send_response self if @imagen.nil?
  end

  def image_content_type(file_name)
    MIME::Types.type_for(file_name).first&.content_type || 'application/octet-stream'
  end

  def enqueue_file_restore(imagen)
    RestoreImagenFileJob.perform_later(imagen.id)
  rescue StandardError => error
    Rails.logger.warn("No se pudo programar la restauración de la imagen #{imagen.id}: #{error.message}")
  end

  def set_file_image
    @file_image = if user_signed_in?
      Imagen.find_by(file_name: params[:file_name])
    else
      Imagen.find_by(file_name: params[:file_name], origen_img_type: 'Divisa')
    end
  end

  def validate_file_access!
    return if user_signed_in? || @file_image

    render json: { msg: "Para realizar esta accion debe de iniciar sesión.", action: "close_session" }, status: HTTP_STATUS_CODE[:unauthorized]
  end
end
