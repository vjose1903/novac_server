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
		unless current_user
			return render json: { data: nil, msg: ['Para anular una nota debe iniciar sesión.'] }, status: :unauthorized
		end

		nota = Nota.find_by(id: params[:id])
		unless nota
			return render json: { data: nil, msg: ['No se encontró la nota solicitada.'] }, status: :not_found
		end

		permiso = permiso_cancelacion_nota(nota)
		unless permiso && current_user.roles_permisos_acciones
			.joins(permiso_accion: %i[permiso accion])
			.where(permisos: { descripcion: permiso }, acciones: { descripcion: 'cancelar_nota' })
			.exists?
			return render json: { data: nil, msg: ['No tiene permiso para anular esta nota.'] }, status: :forbidden
		end

		parametros_anulacion = params.permit(:id, :idempotency_key, :motivo_anulacion, nota: [:idempotency_key, :motivo_anulacion])
		parametros_anulacion[:id] = nota.id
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

		def permiso_cancelacion_nota(nota)
			tipo = nota.tipo_factura_id.to_i
			return 'nota_credito' if [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i).include?(tipo)
			return 'nota_debito' if [TiposNotasId.debito, TiposNotasId.debito_electronica].compact.map(&:to_i).include?(tipo)

			nil
		end
end
