class TransferenciasController < ApplicationController
  before_action :authorize_liquidation_action!, only: [:liquidaciones, :liquidar_salida, :liquidar_entrada, :revertir_liquidacion]
  before_action :set_transferencia, only:[ :show, :anularTransferencia, :liquidaciones, :liquidar_salida, :liquidar_entrada, :revertir_liquidacion ]

  # GET /transferencias
  def index
    return Response.new(params, nil, Transferencia.all.where({ estado: true}).order('id ASC').includes(Transferencia.models_includes), nil, { all: true }).send_response self
  end

  # GET /transferencias/1
  def show
    return Response.new(params, nil, @transferencia, nil, { all: true }).send_response self
  end

  def  getTransferenciasFiltradas
    resultado = Transferencia.filtrarTransferencias(params, parse_pagination_params(params))
    resultado.send_response self
  end

  def crear_actualizar_transferencia
    res = Transferencia.create_update_transferencia(params)
    res.send_response self
  end

  # POST /transferencias
  def create
    crear_actualizar_transferencia
  end

  # PATCH/PUT /transferencias/1
  def update
    crear_actualizar_transferencia
  end

  # DELETE /transferencias/anular/1
  def anularTransferencia
    resultado = @transferencia.anular_registro
    resultado.send_response self
  end

  def liquidaciones
    render json: { data: liquidaciones_service.consultar(transferencia: @transferencia), msg: [] }, status: :ok
  rescue Contabilidad::LiquidacionesTransferencias::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def liquidar_salida
    liquidar_pierna!('salida')
  end

  def liquidar_entrada
    liquidar_pierna!('entrada')
  end

  def revertir_liquidacion
    liquidacion = @transferencia.liquidaciones_transferencias.find(params[:liquidacion_id])
    reversion = liquidaciones_service.revertir!(
      liquidacion: liquidacion,
      motivo: parametros_reversion[:motivo],
      evidencia_reverso_bancario: parametros_reversion[:evidencia_reverso_bancario],
      request_key: parametros_reversion[:request_key],
      actor: current_user
    )
    render json: { data: { reversion_id: reversion.id, liquidacion_id: reversion.liquidacion_transferencia_id,
      fecha_efectiva: reversion.fecha_efectiva.iso8601 }, msg: ['La pierna de transferencia fue revertida contablemente.'] }, status: :ok
  rescue ActiveRecord::RecordNotFound
    render json: { data: nil, msg: ['La transferencia o liquidación indicada no existe.'] }, status: :not_found
  rescue ActionController::ParameterMissing => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  rescue Contabilidad::LiquidacionesTransferencias::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def liquidar_pierna!(pierna)
    atributos = parametros_liquidacion
    liquidaciones_service.liquidar!(
      transferencia: @transferencia,
      pierna: pierna,
      fecha_liquidacion: atributos[:fecha_liquidacion],
      request_key: atributos[:request_key],
      actor: current_user
    )
    render json: { data: liquidaciones_service.consultar(transferencia: @transferencia),
      msg: ["La pierna de #{pierna} fue liquidada correctamente."] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::LiquidacionesTransferencias::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def liquidaciones_service
    @liquidaciones_service ||= Contabilidad::LiquidacionesTransferencias.new
  end

  def parametros_liquidacion
    params.require(:liquidacion).permit(:fecha_liquidacion, :request_key)
  end

  def parametros_reversion
    params.require(:reversion).permit(:motivo, :evidencia_reverso_bancario, :request_key)
  end

  def authorize_liquidation_action!
    accion = action_name == 'liquidaciones' ? 'read_one' : action_name
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'transferencia' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para consultar, liquidar o revertir transferencias.'] }, status: :forbidden
  end
    # Use callbacks to share common setup or constraints between actions.
    def set_transferencia
      respuesta = set_entidad(Transferencia, params)
      @transferencia = respuesta.get_data

      return respuesta.send_response self if @transferencia.nil?
    end
end
