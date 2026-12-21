class CuadreCajasController < ApplicationController
  before_action :set_cuadre, only: [:show, :update, :destroy, :submit, :approve, :reject, :reopen, :update_notes]
  before_action :autorizar_reapertura_cuadre!, only: :reopen

  # GET /cuadre_cajas
  def index
    resultado = CuadreCaja.listado(params)
    resultado.send_response self
  end

  # GET /cuadre_cajas/1
  def show
    return Response.new(params, nil, @cuadre_caja, nil, {all: true}).send_response self
  end


  # POST /cuadre_cajas
  def create
    resultado = CuadreCaja.makecuadre(params)
    resultado.send_response self
  end

  def update
    resultado = CuadreCaja.update_detailed_closing(@cuadre_caja, params)
    resultado.send_response self
  end

  def systemIncomePreview
    resultado = CuadreCaja.prepare_closing(params)
    resultado.send_response self
  end

  def prepare
    resultado = CuadreCaja.prepare_closing(params)
    resultado.send_response self
  end

  def estado_caja
    accion = params[:accion].to_s
    permiso = { 'abrir' => 'cuadre_caja_create', 'cerrar' => 'cuadre_caja_create', 'reabrir' => 'cuadre_caja_reopen_caja' }[accion]
    raise ArgumentError, 'Acción de caja inválida.' unless permiso
    return unless autorizar_permiso_cuadre!(permiso)

    fecha = Date.iso8601(params[:fecha_operativa].to_s)
    resultado = CajaOperativa.transaction do
      CajaOperativa.lock_state!
      caja = CajaOperativa.cambiar!(fecha: fecha, accion: accion, usuario: current_user, motivo: params[:motivo])
      CajaOperativa.payload(caja)
    end
    Response.new.tap { |res| res.set_data(resultado) }.send_response self
  rescue ArgumentError, ActiveRecord::RecordInvalid => e
    Response.new.tap do |res|
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg(e.message)
    end.send_response self
  end

  # Comprueba las reglas sin cambiar el estado; el POST vuelve a verificarlas.
  def validar_reapertura_caja
    return unless autorizar_permiso_cuadre!('cuadre_caja_reopen_caja')

    fecha = Date.iso8601(params[:fecha_operativa].to_s)
    CajaOperativa.transaction do
      CajaOperativa.lock_state!(shared: true)
      CajaOperativa.validar_fecha_cambio!(fecha)
      caja = CajaOperativa.find_or_initialize_by(fecha_operativa: fecha)
      cuadre = CuadreCaja.blocking_for_documents_on(fecha).order(id: :desc).first
      CajaOperativa.validar_reapertura!(caja, cuadre)
    end
    Response.new.tap { |res| res.set_data({ puede_reabrir: true }) }.send_response self
  rescue ArgumentError => e
    Response.new.tap do |res|
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg(e.message)
    end.send_response self
  end

  def submit
    if detailed_closing_changes?
      event_type = @cuadre_caja.status == 'reopened' ? 'resubmitted' : 'submitted'
      resultado = CuadreCaja.update_detailed_closing(@cuadre_caja, submitted_params, event_type)
      return resultado.send_response self
    end

    if @cuadre_caja.status == 'reopened'
      resultado = Response.new
      resultado.set_status(HTTP_STATUS_CODE[:conflict])
      resultado.add_msg('Debe enviar los datos modificados del cuadre para volver a enviarlo')
      return resultado.send_response self
    end

    transition('submitted')
  end

  def approve
    transition('approved')
  end

  def reject
    transition('rejected')
  end

  def reopen
    transition('reopened')
  end

  def update_notes
    notes = params.key?(:notes) ? params[:notes] : params[:observaciones]
    resultado = CuadreCaja.update_notes(@cuadre_caja, { notes: notes })
    resultado.send_response self
  end

  def checkTodayCuadre
    return Response.new(params, nil, { existe_cuadre_hoy: CuadreCaja.submitted_or_approved_today?,
      estado_caja: CajaOperativa.payload }, nil, {all: true}).send_response self
  end

  def checkDateTimeCuadre
    resultado = CuadreCaja.check_document_datetime(params)
    resultado.send_response self
  end

  # DELETE /cuadre_cajas/1
  def destroy
    if @cuadre_caja.approved?
      resultado = Response.new
      resultado.set_status(HTTP_STATUS_CODE[:conflict])
      resultado.add_msg('No se puede eliminar un cuadre aprobado')
      return resultado.send_response self
    end

    resultado = borrar_entidad(@cuadre_caja)
    resultado.send_response self
  end

  private

  def autorizar_reapertura_cuadre!
    autorizar_permiso_cuadre!('cuadre_caja_reopen')
  end

  def autorizar_permiso_cuadre!(permiso)
    return true if current_user && current_user.get_permisos.any? { |registro| registro['permiso'] == permiso }

    render json: { data: nil, msg: ['No tienes permiso para realizar esta acción de caja.'] }, status: :forbidden
    false
  end

  def transition(status)
    if system_has_contabilidad == true && %w[approved reopened].include?(status)
      accion = status == 'approved' ? 'approve' : 'reopen'
      autorizado = current_user && current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'cuadre_caja' }, acciones: { descripcion: accion }).exists?
      return render json: { data: nil, msg: ['No tiene permiso para esta acción del cuadre.'] }, status: :forbidden unless autorizado
    end
    resultado = @cuadre_caja.transition_to!(status, get_current_user, params[:reason] || params[:motivo],
      fecha_efectiva: params[:fecha_efectiva])
    resultado.send_response self
  end

  def submitted_params
    data = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h

    if data['cuadre_caja'].present?
      data['cuadre_caja']['status'] = 'submitted'
    else
      data['status'] = 'submitted'
    end

    data
  end

  def detailed_closing_changes?
    data = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h
    attrs = data['cuadre_caja'] || data
    keys = %w[
      denominaciones denominations movimientos movements next_day_cash_fund
      fondo_caja_siguiente fondo_para_siguiente_dia reconciliation_tolerance
      tolerancia notes observaciones
    ]

    keys.any? { |key| attrs.key?(key) }
  end

  # Use callbacks to share common setup or constraints between actions.
  def set_cuadre
    respuesta = set_entidad(CuadreCaja, params)
    @cuadre_caja = respuesta.get_data

    return respuesta.send_response self if @cuadre_caja.nil?
  end

end
