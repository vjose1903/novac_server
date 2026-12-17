class NotasEstadosFinancierosController < ApplicationController
  before_action :autorizar!

  def index
    filtros = params.permit(:desde, :hasta, :anterior_desde, :anterior_hasta).to_h
    notas = NotaEstadoFinanciero.where(filtros).order(:clave, version: :desc)
    render json: { data: notas.as_json(except: :estados_snapshot), msg: [] }
  end

  def show
    nota = NotaEstadoFinanciero.find(params[:id])
    render json: { data: Contabilidad::NotasEstadosFinancieros.new.estado(nota), msg: [] }
  rescue ActiveRecord::RecordNotFound
    render json: { data: nil, msg: ['Nota no encontrada.'] }, status: :not_found
  end

  def create
    attrs = params.require(:nota).permit(:desde, :hasta, :anterior_desde, :anterior_hasta,
      :clave, :titulo, :contenido, :referencia, :cuenta_contable_id).to_h.symbolize_keys
    nota = Contabilidad::NotasEstadosFinancieros.new.guardar!(atributos: attrs, actor: current_user)
    render json: { data: nota.as_json(except: :estados_snapshot), msg: ['Nota registrada.'] }
  rescue Contabilidad::NotasEstadosFinancieros::Error, ActionController::ParameterMissing => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def autorizar!
    unless current_user
      render json: { data: nil, msg: ['Inicie sesión.'] }, status: :unauthorized
      return
    end
    accion = action_name == 'create' ? 'create_nota_estado_financiero' : 'read_nota_estado_financiero'
    return if current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'reportes_contables' }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para esta acción.'] }, status: :forbidden
  end
end
