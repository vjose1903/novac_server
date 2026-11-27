class NotasController < ApplicationController
  before_action :set_nota, only: [:show, :destroy]

  # GET /notas
	def index
    return Response.new(params, nil, Nota.all.where({ estado: true}).order('id DESC'), nil, {all: true}, Nota.models_includes).send_response self
  end

  # GET /notas/1
  def show
		return Response.new(params, nil, @nota, nil, {all: true}, Nota.models_includes).send_response self
	end

	def getNotasFiltradas
    resultado = Nota.filtrarNota(params, parse_pagination_params(params))
    resultado.send_response self
  end

  # POST /notas
  def create
		resultado = Nota.create_nota(params)
		resultado.send_response self
  end

  # PATCH/PUT /notas/1
  def update
    # if @nota.update(nota_params)
    #   render json: @nota
    # else
    #   render json: @nota.errors, status: :unprocessable_entity
    # end
  end

  def cancelarNota
		parametros_anulacion = params.permit(:id, :idempotency_key, :motivo_anulacion, nota: [:id, :idempotency_key, :motivo_anulacion])
		resultado = Nota.anular_nota(parametros_anulacion)
    resultado.send_response self
  end


  private
    # Use callbacks to share common setup or constraints between actions.
    def set_nota
			respuesta = set_entidad(Nota, params)
			@nota = respuesta.get_data

			return respuesta.send_response self if @nota.nil?
    end
end
