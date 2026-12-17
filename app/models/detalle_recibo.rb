class DetalleRecibo < ApplicationRecord
  belongs_to :recibos_ingreso
  belongs_to :cabecera_factura, optional: true
  belongs_to :apertura_auxiliar_documento, optional: true
  before_validation :vincular_apertura_auxiliar, on: :create
  has_one :aplicacion_recibo_divisa, class_name: 'AplicacionReciboDivisa', dependent: :restrict_with_error

  validate  :has_payment
  before_update :proteger_detalle_con_snapshot_fx
  before_destroy :proteger_detalle_con_snapshot_fx
  before_update :proteger_detalle_apertura
  before_destroy :proteger_detalle_apertura

  def proteger_detalle_apertura
    return unless apertura_auxiliar_documento_id_in_database.present?
    return if !destroyed_by_association && (changes_to_save.keys - %w[is_ultimo updated_at]).empty? && will_save_change_to_is_ultimo?
    errors.add(:base, 'El detalle de apertura es histórico; utilice la reversa de la liquidación.')
    throw(:abort)
  end

  def vincular_apertura_auxiliar
    return unless cabecera_factura&.es_apertura_auxiliar?
    self.apertura_auxiliar_documento = AperturaAuxiliarDocumento.find_by!(cabecera_factura_id: cabecera_factura_id)
    doc = apertura_auxiliar_documento
    unless doc.aprobado? && doc.tipo == 'cxc' && doc.saldo[:divisa] == balance_anterior_factura.to_d.round(6)
      errors.add(:base, 'El saldo de apertura no coincide con el saldo operativo.')
    end
  end

  def self.crear_actualizar_detalle_recibo(params, padre, is_save=false)
    res = Response.new

    detalle_recibo                              = DetalleRecibo.where(:id => params[:id]).first_or_initialize

    res_valid                                   = CabeceraFactura.calculateNextBalanceFactura(params[:cabecera_factura_id], params[:deposito])
    calculo_cabecera                            = res_valid.get_data

    if res_valid.status_valid
      detalle_recibo.balance_anterior_factura   = calculo_cabecera[:balance_anterior]
      detalle_recibo.balance_factura            = calculo_cabecera[:balance]
      detalle_recibo.is_ultimo                  = true
      detalle_recibo.pago_total                 = params[:pago_total]
      detalle_recibo.cabecera_factura_id        = params[:cabecera_factura_id]
      detalle_recibo.deposito                   = params[:deposito]
      detalle_recibo.mora                       = params[:mora]
      detalle_recibo.descripcion                = params[:descripcion]
      detalle_recibo.pago_a_tiempo              = params[:pago_a_tiempo]

      detalle_recibo.valid?

      detalle_recibo.errors.delete(:recibos_ingreso) if !is_save

      res_valid                                 = detalle_recibo.ajustarBalanceCliente(params)
      res_valid                                 = detalle_recibo.set_last_recibo_no_ultimo                         if res_valid.status_valid
      res_valid                                 = CabeceraFactura.payFactura(params[:cabecera_factura_id], params, for_receipt: true) if res_valid.status_valid

      if res_valid.status_valid && detalle_recibo.errors.empty? && (!is_save || (is_save && detalle_recibo.save!))
        res.set_data({:devolucion => {:monto => calculo_cabecera[:devolucion], :numero_comprobante => calculo_cabecera[:factura]['numero_comprobante'], :factura_id => calculo_cabecera[:factura]['id'] }, :detalle => detalle_recibo})
      else
        res.add_msgs(res_valid.get_msgs.to_a)
        res.add_msgs(detalle_recibo.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

    else
      res.add_msgs(res_valid.get_msgs.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end
    return res
    transaction_rollback if !detalle_recibo.errors.empty? || !res.status_valid
  end

  #  --------------------------------------------------------------------------------------------------------------------------------

  def set_last_recibo_no_ultimo
    res = Response.new

    last_recibo = DetalleRecibo.get_last_recibo_by_cabecera_factura(self.cabecera_factura_id)

    if !last_recibo.nil? && !last_recibo.update({ is_ultimo: false })
      res.add_msgs(last_recibo.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end


  #  --------------------------------------------------------------------------------------------------------------------------------

  def self.get_last_recibo_by_cabecera_factura(id_cabecera)

    last_recibo = DetalleRecibo
    .joins("inner join recibos_ingresos on recibos_ingresos.id = detalle_recibos.recibos_ingreso_id")
    .where("detalle_recibos.cabecera_factura_id=#{id_cabecera} and detalle_recibos.is_ultimo = true")
    .order("detalle_recibos.created_at DESC")
    .limit(1)

    return last_recibo[0]
  end
  #  --------------------------------------------------------------------------------------------------------------------------------

  def ajustarBalanceCliente(params)
    res = Response.new

    cabecera_factura = self.cabecera_factura
    if cabecera_factura&.divisa&.is_principal == false
      return res
    end
    resultCliente    = Cliente.calculate_balance_cliente(cabecera_factura.cliente_id, params[:deposito], "-", true)

    unless resultCliente.status_valid
      res.add_msg(resultCliente.get_msgs.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  #  --------------------------------------------------------------------------------------------------------------------------------

  def self.validar_e_inicializar(items, padre)
    res_valid       = Response.new
    object_valid    = {:detalles => [], :devoluciones => []}

    items.each do |item|
      res_temp      = self.crear_actualizar_detalle_recibo(item, padre, !item[:id].nil?)

      if res_temp.status_valid
        respuesta   = res_temp.get_data
        object_valid[:devoluciones].push(respuesta[:devolucion]) if respuesta[:devolucion][:monto] > 0
        object_valid[:detalles].push(respuesta[:detalle])
      else
        return res_temp
      end
    end

    res_valid.set_data object_valid
    return res_valid
  end

  private 

  def proteger_detalle_con_snapshot_fx
    return unless AplicacionReciboDivisa.exists?(detalle_recibo_id: id)
    cambios = changes_to_save.keys - %w[updated_at]
    return if will_save_change_to_is_ultimo? && cambios == ['is_ultimo']

    errors.add(:base, 'El detalle tiene un snapshot FX append-only y no se puede editar ni eliminar.')
    throw(:abort)
  end

  def has_payment
    payment = (self.deposito || 0 ) + (self.mora || 0)
    if payment == 0 
      errors.add(:has_payment, "El deposito del recibo debe de ser mayor a 0.")
    end
  end
end
