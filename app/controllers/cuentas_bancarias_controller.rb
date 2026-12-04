class CuentasBancariasController < ApplicationController
  before_action :set_cuenta_bancaria, only: [ :show, :destroy ]

  # GET /cuentas_bancarias
  def index
    return Response.new(params, nil, CuentaBancaria.all.order('id ASC'), nil, { all: true }).send_response self
  end

  # GET /cuentas_bancarias/1
  def show
    return Response.new(params, nil, @cuenta_bancaria, nil, { all: true }).send_response self
  end

  def crear_actualizar_cuenta_bancaria
    resultado = CuentaBancaria.create_update_cuenta_bancaria(params, nil, true)
    resultado.send_response self
  end

  # POST /cuentas_bancarias
  def create
    crear_actualizar_cuenta_bancaria
  end

  # PATCH/PUT /cuentas_bancarias/1
  def update
    crear_actualizar_cuenta_bancaria
  end

  # DELETE /cuentas_bancarias/1
  def destroy
    resultado = nil
    CuentaBancaria.transaction do
      Contabilidad::AdvisoryLock.acquire!('cuenta-bancaria-mapping')
      cuenta_bancaria = CuentaBancaria.lock.order(:id).find_by(id: params[:id])

      unless cuenta_bancaria
        resultado = Response.new
        resultado.add_msg('No se encontró la cuenta bancaria solicitada.')
        resultado.set_status(HTTP_STATUS_CODE[:not_found])
        next
      end

      if cuenta_bancaria.tiene_detalles_gl?
        resultado = Response.new
        resultado.add_msg('No se puede eliminar ni desactivar esta cuenta bancaria porque tiene movimientos GL; conserve la relación para el historial y la conciliación.')
        resultado.set_status(HTTP_STATUS_CODE[:conflict])
        next
      end

      acciones = { deleted: false, disabled: false }.with_indifferent_access
      begin
        CuentaBancaria.transaction(requires_new: true) { cuenta_bancaria.destroy! }
        acciones[:deleted] = true
      rescue ActiveRecord::RecordNotDestroyed, ActiveRecord::InvalidForeignKey
        cuenta_bancaria.estado = false
        if cuenta_bancaria.save
          acciones[:disabled] = true
        else
          resultado = Response.new
          resultado.add_msgs(cuenta_bancaria.errors.full_messages.presence || ['No se pudo eliminar ni desactivar la cuenta bancaria.'])
          resultado.set_status(HTTP_STATUS_CODE[:conflict])
          next
        end
      end

      if acciones[:disabled]
        borrar_entidad(cuenta_bancaria.cuenta_contable)       unless cuenta_bancaria.cuenta_contable.nil?
        borrar_entidad(cuenta_bancaria.cuenta_contable_prima) unless cuenta_bancaria.cuenta_contable_prima.nil?
      end

      resultado = Response.new
      resultado.set_data(acciones)
      resultado.add_msg(traducir(:borrar_un, entidad: 'modelo.cuenta_bancaria'))
    end

    resultado.send_response self
  end

  private

    def set_cuenta_bancaria
      respuesta = set_entidad(CuentaBancaria, params)
      @cuenta_bancaria  = respuesta.get_data

      return respuesta.send_response self if @cuenta_bancaria.nil?
    end
end
