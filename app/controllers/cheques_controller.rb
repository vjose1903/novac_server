class ChequesController < ApplicationController
  before_action :set_cheque, only: %i[ show update destroy anularCheque ]
  before_action :authorize_liquidation_action!, only: %i[ liquidacion liquidar revertir_liquidacion ]
  before_action :set_cheque_for_liquidation, only: %i[ liquidacion liquidar revertir_liquidacion ]

  # GET /cheques
  def index
    return Response.new(params, nil, Cheque.all.where({ estado: STATUS.active }).order('id DESC'), nil, { all: true }).send_response self
  end

  # GET /cheques/1
  def show
    return Response.new(params, nil, @cheque, nil, { all: true }).send_response self
  end

  def getChequesFiltrados
    resultado = Cheque.filtrarCheques(params, parse_pagination_params(params))
    resultado.send_response self
  end

  def manage_cheques
    resultado = Cheque.manage_cheque( params )
    resultado.send_response self
  end

  # POST /cheques
  def create
    manage_cheques
  end

  # PATCH/PUT /cheques/1
  def update
    manage_cheques
  end

  def anularCheque
    resultado = @cheque.anular_registro
    resultado.send_response self
  end

  def liquidacion
    data = ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      liquidaciones_service.consultar(cheque: @cheque)
    end
    render json: { data: data, msg: [] }, status: :ok
  rescue Contabilidad::LiquidacionesCheques::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def liquidar
    atributos = params.require(:liquidacion).permit(:fecha_liquidacion, :request_key, :evidencia_bancaria)
    liquidaciones_service.liquidar!(cheque: @cheque, fecha_liquidacion: atributos[:fecha_liquidacion],
      request_key: atributos[:request_key], evidencia_bancaria: atributos[:evidencia_bancaria], actor: current_user)
    data = ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      liquidaciones_service.consultar(cheque: @cheque)
    end
    render json: { data: data, msg: ['El cheque fue liquidado contablemente.'] }, status: :created
  rescue ActionController::ParameterMissing, Contabilidad::LiquidacionesCheques::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def revertir_liquidacion
    atributos = params.require(:reversion).permit(:fecha_efectiva, :motivo, :evidencia_reverso_bancario, :request_key)
    liquidacion_id = params.require(:liquidacion_id)
    reversion = liquidaciones_service.revertir!(cheque: @cheque, liquidacion_id: liquidacion_id,
      fecha_efectiva: atributos[:fecha_efectiva], motivo: atributos[:motivo],
      evidencia_reverso_bancario: atributos[:evidencia_reverso_bancario], request_key: atributos[:request_key], actor: current_user)
    render json: { data: { reversion_id: reversion.id, liquidacion_id: reversion.liquidacion_contable_cheque_id,
      fecha_efectiva: reversion.fecha_efectiva.iso8601 }, msg: ['La liquidación del cheque fue revertida.'] }, status: :ok
  rescue ActionController::ParameterMissing, Contabilidad::LiquidacionesCheques::ErrorOperacion => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  # DELETE /cheques/1
  def destroy
    resultado = @cheque.anular_registro
    resultado.send_response self
  end

  private
    def liquidaciones_service
      @liquidaciones_service ||= Contabilidad::LiquidacionesCheques.new
    end

    def authorize_liquidation_action!
      accion = { 'liquidacion' => 'read_one', 'liquidar' => 'liquidar', 'revertir_liquidacion' => 'revertir_liquidacion' }.fetch(action_name)
      unless current_user
        render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
        return
      end
      autorizado = current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'cheque' }, acciones: { descripcion: accion }).exists?
      return if autorizado
      render json: { data: nil, msg: ['No tiene permiso para consultar, liquidar o revertir cheques.'] }, status: :forbidden
    end

    def set_cheque_for_liquidation
      respuesta = set_entidad(Cheque, params)
      @cheque = respuesta.get_data
      return respuesta.send_response self if @cheque.nil?
    end

    def set_cheque
      respuesta = set_entidad(Cheque, params)
      @cheque   = respuesta.get_data

      return respuesta.send_response self if @cheque.nil?
    end
end
