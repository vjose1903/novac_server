class PeriodosFiscalesController < ApplicationController
  before_action :set_periodo_fiscal, only: [ :show, :destroy ]
  before_action :authorize_month_transition!, only: %i[openMonth closeMonth reopenMonth]

  # GET /periodos_fiscales
  def index
    if has_filter_target(params)
      resultado = PeriodoFiscal.filtrar(params[:filter_target], parse_pagination_params(params))
      resultado.send_response self
    else

      return Response.new(params, nil, PeriodoFiscal.all.where({ estado: true}).order('id DESC'), nil, {all: true}).send_response self

    end
  end

  # GET /periodos_fiscales/1
  def show
    return Response.new(params, nil, @periodo_fiscal, nil, {all: true}).send_response self
  end

  def crear_actualizar_periodo_fiscal
    resultado = PeriodoFiscal.create_periodo_fiscal(params, true)
    resultado.send_response self
  end

  # POST /periodos_fiscales
  def create
    crear_actualizar_periodo_fiscal
  end

  # PATCH/PUT /periodos_fiscales/1
  def update
    resultado = Response.new
    resultado.set_status(HTTP_STATUS_CODE[:conflict])
    resultado.add_msg('Los períodos fiscales no se editan por este endpoint. Use las acciones de transición para cambiar el estado de un mes.')
    resultado.send_response self
  end

  # DELETE /periodos_fiscales/1
  def destroy
    resultado = borrar_entidad(@periodo_fiscal)
    resultado.send_response self
  end

  def openNewPeriodo
    resultado = PeriodoFiscal.open_new_periodo()
    resultado.send_response self
  end
  def isOpenMonth
    isOpen    = PeriodoFiscal.is_open_month(params[:fecha])

    resultado =  Response.new(params, nil, {isOpen: isOpen}, nil, nil)
    resultado.send_response self
  end

  def openMonth
    transition_month('open_month')
  end

  def closeMonth
    transition_month('close_month')
  end

  def reopenMonth
    transition_month('reopen_month')
  end


  private

    def authorize_month_transition!
      accion = {
        'openMonth' => 'open_month',
        'closeMonth' => 'close_month',
        'reopenMonth' => 'reopen_month'
      }.fetch(action_name)

      unless current_user
        render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
        return
      end

      autorizado = current_user.roles_permisos_acciones
        .joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'periodo_fiscal' }, acciones: { descripcion: accion })
        .exists?
      return if autorizado

      render json: { data: nil, msg: ['No tiene permiso para realizar esta acción.'] }, status: :forbidden
    end

    def transition_month(accion)
      parametros = monthly_transition_params
      return parametros.send_response(self) if parametros.is_a?(Response)

      resultado = Contabilidad::TransicionMensualPeriodoFiscal.new(
        periodo_id: params[:id],
        mes: parametros[:mes],
        accion: accion,
        actor: current_user,
        motivo: parametros[:motivo]
      ).ejecutar
      resultado.send_response self
    rescue Contabilidad::TransicionMensualPeriodoFiscal::ErrorTransicion => error
      resultado = Response.new
      resultado.set_status(HTTP_STATUS_CODE[:bad_request])
      resultado.add_msg(error.message)
      resultado.send_response self
    end

    def monthly_transition_params
      body_keys = request.request_parameters.keys.map(&:to_s)
      query_keys = request.query_parameters.keys.map(&:to_s)
      unless (body_keys - %w[mes motivo]).empty? && query_keys.empty?
        resultado = Response.new
        resultado.set_status(HTTP_STATUS_CODE[:bad_request])
        resultado.add_msg('Solo se permiten los campos mes y motivo en la solicitud.')
        return resultado
      end

      permitidos = params.permit(:mes, :motivo)
      if permitidos[:mes].blank?
        resultado = Response.new
        resultado.set_status(HTTP_STATUS_CODE[:bad_request])
        resultado.add_msg('Debe indicar el mes como número entre 1 y 12.')
        return resultado
      end

      permitidos
    end

    # Use callbacks to share common setup or constraints between actions.
    def set_periodo_fiscal
      respuesta = set_entidad(PeriodoFiscal, params)
      @periodo_fiscal = respuesta.get_data

      return respuesta.send_response self if @periodo_fiscal.nil?
  end
end
