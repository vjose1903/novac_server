class RevaluacionesAuxiliaresFxController < ApplicationController
  include RevaluacionAuxiliarFxApi
  PERMISO = 'revaluacion_auxiliar_fx'.freeze
  ACCIONES = { 'index' => 'read_all', 'show' => 'read_one', 'create' => 'create', 'revertir' => 'update' }.freeze

  def index
    if params[:fecha_corte].present?
      render json: { data: revaluacion_fx.previsualizar(fecha_corte: params[:fecha_corte]), msg: [] }
    else
      render json: { data: RevaluacionAuxiliarFx.order(fecha: :desc, id: :desc).limit(500).map { |r| resumen(r) }, msg: [] }
    end
  end

  def show
    render json: { data: resumen(RevaluacionAuxiliarFx.find(params[:id]), lineas: true), msg: [] }
  end

  def create
    p = params.require(:revaluacion_auxiliar_fx).permit(:fecha_corte, :request_key,
      tasas: %i[divisa_id tasa_cambio_id tasa fecha_tasa motivo])
    r = revaluacion_fx.crear!(fecha_corte: p[:fecha_corte], request_key: p[:request_key], tasas: p[:tasas] || [], actor: current_user)
    render json: { data: resumen(r, lineas: true), msg: ['Revaluación registrada.'] }, status: :created
  end

  def revertir
    p = params.permit(:fecha, :request_key, :motivo)
    r = revaluacion_fx.revertir!(id: params[:id], fecha: p[:fecha], request_key: p[:request_key], motivo: p[:motivo], actor: current_user)
    render json: { data: resumen(r, lineas: true), msg: ['Reversa registrada.'] }, status: :created
  end

  private

  def resumen(r, lineas: false)
    data = r.as_json.merge('reversa_id' => r.reversa&.id)
    data['lineas'] = r.lineas.order(:id).as_json if lineas
    data
  end
end
