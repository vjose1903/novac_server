class ConfiguracionesEntidadesCuentasController < ApplicationController
  before_action :authorize_create!, only: [:create, :opciones_alta]
  before_action :set_configuracion_entidad_cuenta, only: [:show, :update]

  # GET /configuraciones_entidades_cuentas
  def index

    if has_filter_target(params)
      resultado      = ConfiguracionEntidadCuenta.filtrar(params, get_parametros_opcionales)
      resultado.send_response self
    else
      return Response.new(params, nil, ConfiguracionEntidadCuenta.all.order('id DESC').includes(ConfiguracionEntidadCuenta.models_includes), nil, {all: true}).send_response self
    end
  end

  # GET /configuraciones_entidades_cuentas/1
  def show
    return Response.new(params, nil, @configuracion_entidad_cuenta, nil, {all: true}).send_response self
  end

  def create
    configuracion = servicio_creacion.crear!(atributos: configuracion_entidad_cuenta_params.to_h)
    response = Response.new
    response.set_data(configuracion, { all: true })
    response.add_msg('Configuración entidad cuenta creada correctamente.')
    response.set_status(HTTP_STATUS_CODE[:created])
    response.send_response self
  rescue Contabilidad::ConfiguracionesEntidadesCuentas::ErrorOperacion => error
    render json: { data: nil, msg: error.errores }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => error
    render json: { data: nil, msg: error.record.errors.full_messages }, status: :unprocessable_entity
  end

  def opciones_alta
    render json: { data: servicio_creacion.opciones_alta, msg: [] }, status: :ok
  end


  def actualizar_configuracion_entidad_cuenta
    resultado = ConfiguracionEntidadCuenta.create_update_configuracion_entidad_cuenta(params, @configuracion_entidad_cuenta, true)
    resultado.send_response self
  end

  # PATCH/PUT /configuraciones_entidades_cuentas/1
  def update
    actualizar_configuracion_entidad_cuenta
  end

  def get_parametros_opcionales
    return {
      all:                   params.has_key?(:all) ? params[:all]                                               : true,
    }
  end

  private

    def authorize_create!
      unless current_user
        render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
        return
      end

      autorizado = current_user.roles_permisos_acciones
        .joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'configuracion_entidad_cuenta' }, acciones: { descripcion: 'create' })
        .exists?
      return if autorizado

      render json: { data: nil, msg: ['No tiene permiso para crear configuraciones de cuentas contables.'] }, status: :forbidden
    end

    def configuracion_entidad_cuenta_params
      params.require(:configuracion_entidad_cuenta).permit(
        :descripcion, :entidad, :key, :is_nacional, :cuenta_contable_id,
        :has_comun, :has_individual, :has_categoria, :has_sub_categoria, :agrupacion_default
      )
    end

    def servicio_creacion
      @servicio_creacion ||= Contabilidad::ConfiguracionesEntidadesCuentas.new
    end

    # Use callbacks to share common setup or constraints between actions.
    def set_configuracion_entidad_cuenta
      respuesta = set_entidad(ConfiguracionEntidadCuenta, params)
      @configuracion_entidad_cuenta = respuesta.get_data

      return respuesta.send_response self if @configuracion_entidad_cuenta.nil?
    end

end
