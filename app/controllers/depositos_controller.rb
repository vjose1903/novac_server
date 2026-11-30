class DepositosController < ApplicationController
  before_action :authorize_liquidation_action!, only: [:liquidacion, :liquidar, :revertir_liquidacion]
  before_action :set_deposito, only: [ :show, :anularDeposito, :liquidacion, :liquidar, :revertir_liquidacion ]

  # GET /depositos
  def index
    return Response.new(params, nil, Deposito.all.where({ estado: true}).order('id ASC').includes(Deposito.models_includes), nil, { all: true }).send_response self
  end

  # GET /depositos/1
  def show
    return Response.new(params, nil, @deposito, nil, { all: true }).send_response self
  end

  def getDepositosFiltrados
    resultado = Deposito.filtrarDepositos(params, parse_pagination_params(params))
    resultado.send_response self
  end
  def crear_actualizar_deposito
    res = Deposito.create_update_deposito(params)
    res.send_response self
  end

  # POST /depositos
  def create
    crear_actualizar_deposito
  end

  # PATCH/PUT /depositos/1
  def update
    crear_actualizar_deposito
  end


	# DELETE /depositos/anular/1
  def anularDeposito
    resultado = @deposito.anular_registro
    resultado.send_response self
  end

  def liquidacion
    data = ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      liquidaciones_service.consultar(deposito: @deposito)
    end
    render json: { data: data, msg: [] }, status: :ok
  rescue Contabilidad::LiquidacionesDepositos::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def liquidar
    atributos = params.require(:liquidacion).permit(:fecha_liquidacion, :request_key, :evidencia_bancaria)
    liquidaciones_service.liquidar!(deposito: @deposito, fecha_liquidacion: atributos[:fecha_liquidacion],
      request_key: atributos[:request_key], evidencia_bancaria: atributos[:evidencia_bancaria], actor: current_user)
    data = ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      liquidaciones_service.consultar(deposito: @deposito)
    end
    render json: { data: data,
      msg: ['El depósito fue liquidado contablemente.'] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::LiquidacionesDepositos::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def revertir_liquidacion
    atributos = params.require(:reversion).permit(:motivo, :evidencia_reverso_bancario, :request_key)
    liquidacion_id = params.require(:liquidacion_id)
    reversion = liquidaciones_service.revertir!(deposito: @deposito, liquidacion_id: liquidacion_id,
      motivo: atributos[:motivo], evidencia_reverso_bancario: atributos[:evidencia_reverso_bancario],
      request_key: atributos[:request_key], actor: current_user)
    render json: { data: { reversion_id: reversion.id, liquidacion_id: reversion.liquidacion_deposito_id,
      fecha_efectiva: reversion.fecha_efectiva.iso8601 }, msg: ['La liquidación del depósito fue revertida.'] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::LiquidacionesDepositos::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def liquidaciones_service
    @liquidaciones_service ||= Contabilidad::LiquidacionesDepositos.new
  end

  def authorize_liquidation_action!
    accion = { 'liquidacion' => 'read_one', 'liquidar' => 'liquidar', 'revertir_liquidacion' => 'revertir_liquidacion' }.fetch(action_name)
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end
    autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'deposito' }, acciones: { descripcion: accion }).exists?
    return if autorizado
    render json: { data: nil, msg: ['No tiene permiso para consultar, liquidar o revertir depósitos.'] }, status: :forbidden
  end
    # Use callbacks to share common setup or constraints between actions.
    def set_deposito
      respuesta = set_entidad(Deposito, params)
      @deposito = respuesta.get_data

      return respuesta.send_response self if @deposito.nil?
    end
end
