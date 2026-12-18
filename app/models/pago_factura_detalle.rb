class PagoFacturaDetalle < ApplicationRecord
  belongs_to :pago_factura
  belongs_to :cabecera_factura, optional: true
  belongs_to :apertura_auxiliar_documento, optional: true
  before_validation :vincular_apertura_auxiliar, on: :create
  before_create :proteger_alta_pago_mixto
  has_one :aplicacion_pago_factura_divisa, class_name: 'AplicacionPagoFacturaDivisa', dependent: :restrict_with_error
  has_many :partidas_cuentas_pagar_divisas, class_name: 'PartidaCuentaPagarDivisa', dependent: :restrict_with_error

	validates :deposito,    presence: { :message => 'El pago no esta completado.' }, numericality: { greater_than: 0, :message => 'El deposito del pago debe de ser mayor a 0.' }
  before_update :proteger_snapshot_cxp_fx
  before_destroy :proteger_borrado_snapshot_cxp
  before_update :proteger_detalle_apertura
  before_destroy :proteger_detalle_apertura

  private

  def proteger_alta_pago_mixto
    return unless PagoSuplidorLocalMixto.exists?(pago_factura_id: pago_factura_id)

    errors.add(:base, 'Las aplicaciones del pago mixto contabilizado son inmutables.')
    throw(:abort)
  end

  def proteger_detalle_apertura
    return unless apertura_auxiliar_documento_id_in_database.present?
    return if (changes_to_save.keys - %w[is_ultimo updated_at]).empty? && will_save_change_to_is_ultimo?
    errors.add(:base, 'El detalle de apertura es histórico; utilice la reversa de la liquidación.')
    throw(:abort)
  end

  def vincular_apertura_auxiliar
    return unless cabecera_factura&.es_apertura_auxiliar?
    self.apertura_auxiliar_documento = AperturaAuxiliarDocumento.find_by!(cabecera_factura_id: cabecera_factura_id)
  end

  def proteger_snapshot_cxp_fx
    mixto = PagoSuplidorLocalMixto.exists?(pago_factura_id: pago_factura_id_in_database)
    return unless mixto || aplicacion_pago_factura_divisa.present? || partidas_cuentas_pagar_divisas.exists?
    # `is_ultimo` is a derived operational marker used to restore the prior
    # payment after a compensating reversal; it is not part of the FX snapshot.
    cambios_no_operativos = changes_to_save.keys - %w[is_ultimo updated_at]
    return if will_save_change_to_is_ultimo? && cambios_no_operativos.empty?

    errors.add(:base, 'El detalle tiene evidencia contable inmutable y no se puede editar ni eliminar.')
    throw(:abort)
  end

  def proteger_borrado_snapshot_cxp
    return unless PagoSuplidorLocalMixto.exists?(pago_factura_id: pago_factura_id) ||
      aplicacion_pago_factura_divisa.present? || partidas_cuentas_pagar_divisas.exists?

    errors.add(:base, 'El detalle tiene evidencia contable inmutable y no se puede eliminar.')
    throw(:abort)
  end

  public


  def self.crear_actualizar_detalle_pago(params, padre, is_save=false)
    res = Response.new

    detalle_pago                                = PagoFacturaDetalle.where(:id => params[:id]).first_or_create

    res_valid                                   = CabeceraFactura.calculateNextBalanceFactura(params[:cabecera_factura_id], params[:deposito])
    calculo_cabecera                            = res_valid.get_data

    if res_valid.status_valid
      detalle_pago.cabecera_factura_id        = params[:cabecera_factura_id]
      detalle_pago.balance_anterior_factura   = calculo_cabecera[:balance_anterior]
      detalle_pago.balance_factura            = calculo_cabecera[:balance]
      detalle_pago.deposito                   = params[:deposito] > calculo_cabecera[:balance_anterior] ? calculo_cabecera[:balance_anterior] : params[:deposito]
      detalle_pago.is_ultimo                  = true
      detalle_pago.descripcion                = params[:descripcion]
      detalle_pago.pago_a_tiempo              = params[:pago_a_tiempo]

      detalle_pago.valid?

      detalle_pago.errors.delete(:pago_factura) if !is_save

      res_valid                                 = detalle_pago.set_last_pago_no_ultimo
      res_valid                                 = CabeceraFactura.payFactura(params['cabecera_factura_id'], params) if res_valid.status_valid

      if res_valid.status_valid && detalle_pago.errors.empty? && (!is_save || (is_save && detalle_pago.save!))
        res.set_data(detalle_pago)
      else
        res.add_msgs(res_valid.get_msgs.to_a)
        res.add_msgs(detalle_pago.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

    else
      res.add_msgs(res_valid.get_msgs.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end
    return res
    transaction_rollback if !detalle_pago.errors.empty? || !res.status_valid
  end

  #  --------------------------------------------------------------------------------------------------------------------------------

  def set_last_pago_no_ultimo
    res = Response.new

    last_pago = PagoFacturaDetalle.get_last_pago_by_cabecera_factura(self.cabecera_factura_id)

    if !last_pago.nil? && !last_pago.update({ is_ultimo: false })
      res.add_msgs(last_pago.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end


  #  --------------------------------------------------------------------------------------------------------------------------------

  def self.get_last_pago_by_cabecera_factura(id_cabecera)

    last_pago = PagoFacturaDetalle
    .joins('inner join pago_facturas on pago_facturas.id = pago_factura_detalles.pago_factura_id')
    .where("pago_factura_detalles.cabecera_factura_id=#{id_cabecera} and pago_factura_detalles.is_ultimo = true")
    .order('pago_factura_detalles.created_at DESC')
    .limit(1)

    return last_pago.first
  end

  #  --------------------------------------------------------------------------------------------------------------------------------

  def self.validar_e_inicializar(items, padre)
    res_valid       = Response.new
    array_valid     = []

    items.each do |item|
      res_temp      = self.crear_actualizar_detalle_pago(item, padre, !item[:id].nil?)

      if res_temp.status_valid
        respuesta   = res_temp.get_data
        array_valid.push(res_temp.get_data)
      else
        return res_temp
      end
    end

    res_valid.set_data array_valid
    return res_valid
  end
end
