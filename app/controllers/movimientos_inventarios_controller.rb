class MovimientosInventariosController < ApplicationController
  before_action :set_movimientos_inventario, only: [:show, :destroy]

  # GET /movimientos_inventarios
  def index
    @movimientos_inventarios = MovimientosInventario.all

    render json: @movimientos_inventarios
  end

  # GET /movimientos_inventarios/1
  def show
    render json: @movimientos_inventario
  end

  # POST /movimientos_inventarios
	def create
		idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :movimientos_inventarios)
		fingerprint = Inventario::Idempotency.fingerprint(
			Inventario::Idempotency.payload_from(params, wrapper: :movimientos_inventarios).merge(
				'actor_id' => get_current_user['id']
			)
		)
		resultado = MovimientosInventario.movimientos_de_inventario(
			params,
			OperadoresMovimiento.return_operador(params["accion"]),
			DateTime.now.strftime("%d/%m/%Y"),
			'movimiento',
			nil,
			request_key: "movimiento-manual:#{idempotency_key}",
			request_fingerprint: fingerprint,
			evento: 'ajuste_manual'
		)
		resultado.send_response self
	rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => error
		resultado = Response.new
		resultado.add_msg(error.message)
		resultado.set_status(HTTP_STATUS_CODE[:conflict])
		resultado.send_response self
	end

  # DELETE /movimientos_inventarios/1
  def destroy
    resultado = Response.new
    resultado.add_msg('Los movimientos de inventario son parte del historial. Registre un movimiento compensatorio para corregirlo; no se puede borrar.')
    resultado.set_status(HTTP_STATUS_CODE[:conflict])
    resultado.send_response self
  end

  private

  # Use callbacks to share common setup or constraints between actions.
  def set_movimientos_inventario
    @movimientos_inventario = MovimientosInventario.find(params[:id])
  end
end
