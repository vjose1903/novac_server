class ReportesContablesController < ApplicationController
  before_action :authorize_report!

  def libro_mayor
    render json: { data: consultar_reporte(:libro_mayor), msg: [] }, status: :ok
  rescue Contabilidad::ReportesContables::ErrorConsulta => error
    render json: { data: nil, msg: [error.message] }, status: :bad_request
  end

  def balanza_comprobacion
    render json: { data: consultar_reporte(:balanza_comprobacion), msg: [] }, status: :ok
  rescue Contabilidad::ReportesContables::ErrorConsulta => error
    render json: { data: nil, msg: [error.message] }, status: :bad_request
  end

  def estado_resultados
    render json: { data: consultar_reporte(:estado_resultados), msg: [] }, status: :ok
  rescue Contabilidad::ReportesContables::ErrorConsulta => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def balance_general
    render json: { data: consultar_reporte(:balance_general), msg: [] }, status: :ok
  rescue Contabilidad::ReportesContables::ErrorConsulta => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def estado_flujo_efectivo_diagnostico
    render json: { data: consultar_reporte(:estado_flujo_efectivo_diagnostico), msg: [] }, status: :ok
  rescue Contabilidad::ReportesContables::ErrorConsulta => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def estado_flujo_efectivo_cobertura
    render json: { data: consultar_reporte(:estado_flujo_efectivo_cobertura), msg: [] }, status: :ok
  rescue Contabilidad::ReportesContables::ErrorConsulta => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def estado_flujo_efectivo
    render json: { data: consultar_reporte(:estado_flujo_efectivo), msg: [] }, status: :ok
  rescue Contabilidad::ReportesContables::ErrorConsulta => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def cuentas_cobrar_divisas
    resultado = ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      Contabilidad::MonedaExtranjera::CuentasCobrarDivisas.new.reporte(
        as_of: params[:as_of].presence || Date.current.iso8601,
        cliente_id: params[:cliente_id],
        divisa_id: params[:divisa_id],
        page: params[:page] || 1,
        per_page: params[:per_page] || 20
      )
    end
    render json: { data: resultado, msg: [] }, status: :ok
  rescue Contabilidad::MonedaExtranjera::CuentasCobrarDivisas::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def consultar_reporte(nombre)
    ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      servicio.public_send(nombre, request.query_parameters)
    end
  end

  def authorize_report!
    accion = {
      'libro_mayor' => 'read_libro_mayor',
      'balanza_comprobacion' => 'read_balanza_comprobacion',
      'estado_resultados' => 'read_estado_resultados',
      'balance_general' => 'read_balance_general',
      'estado_flujo_efectivo_diagnostico' => 'read_estado_flujo_efectivo',
      'estado_flujo_efectivo_cobertura' => 'read_estado_flujo_efectivo',
      'estado_flujo_efectivo' => 'read_estado_flujo_efectivo',
      'cuentas_cobrar_divisas' => 'read_cuentas_cobrar_divisas'
    }.fetch(action_name)
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'reportes_contables' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para consultar este reporte contable.'] }, status: :forbidden
  end

  def servicio
    @servicio ||= Contabilidad::ReportesContables.new
  end
end
