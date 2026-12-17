class ProduccionesController < ApplicationController
  before_action :set_produccion, only: [:show, :revertir]
  before_action :authorize_reversion!, only: [:revertir]

  # GET /producciones
  def index
    producciones = Produccion.all.includes(:user, :reversion, detalles_produccion: :ingredientes_produccion)
    return Response.new(params, nil, producciones, nil, {all: true}).send_response self
  end

  def capacidades
    return render json: { data: nil, msg: ['Inicie sesión.'] }, status: :unauthorized unless current_user

    render json: { data: { costos_habilitados: Inventario::CapacidadesProduccion.habilitada? }, msg: [] }
  end

  # GET /producciones/1
  def show
    return Response.new(params, nil, @produccion, nil, {all: true}).send_response self
  end

  def getProduccionesFiltradas
    arg = params["arg"]
    resultado = Produccion.filtrarProduccion(arg, parse_pagination_params(params))
    resultado.send_response self
  end

  def revertir
    Produccion.revertir!(params[:id], params, actor: current_user).send_response self
  end


  def crear_actualizar_produccion
		parametros = params
		parametros["id"] = params["id"] if params["id"]

    resultado = Produccion.create_update_produccion(parametros, true)
		resultado.send_response self
	end

  # POST /producciones
  def create
    crear_actualizar_produccion
  end

  # PATCH/PUT /producciones/1
  def update
    crear_actualizar_produccion
  end

  # DELETE /producciones/1
  def destroy
    resultado = Produccion.destruir_con_reversion(params[:id], params)
    resultado.send_response self
  end

  private

  # Use callbacks to share common setup or constraints between actions.
  def set_produccion
    respuesta   = set_entidad(Produccion, params)
    @produccion = respuesta.get_data

    return respuesta.send_response self if @produccion.nil?
  end

  def authorize_reversion!
    unless current_user
      render json: { data: nil, msg: ['Para revertir una producción debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'produccion' }, acciones: { descripcion: 'revertir' })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para revertir producciones.'] }, status: :forbidden
  end
end
