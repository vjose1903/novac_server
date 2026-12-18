class PagoFactura < ApplicationRecord
  belongs_to :user
  belongs_to :suplidor
  belongs_to :tipo_factura

  has_many :pago_factura_detalles, dependent: :destroy
  has_many :aplicaciones_pago_factura_divisas, class_name: 'AplicacionPagoFacturaDivisa', dependent: :restrict_with_error
  has_many :tenders_pago_factura_divisas, class_name: 'TenderPagoFacturaDivisa', dependent: :restrict_with_error
  has_many :partidas_cuentas_pagar_divisas, class_name: 'PartidaCuentaPagarDivisa', dependent: :restrict_with_error
  has_one :reversion_pago_factura_divisa, class_name: 'ReversionPagoFacturaDivisa', dependent: :restrict_with_error
  has_many :metodos_de_pago, as: :metodo_de_pago_able, class_name: 'MetodoDePago', dependent: :destroy
  has_one :cheque, dependent: :restrict_with_error
  has_one :pago_suplidor_local_mixto, dependent: :restrict_with_error
  has_one :reversion_pago_apertura, dependent: :restrict_with_error
  has_one :reversion_pago_contable, dependent: :restrict_with_error
  has_one :contabilizacion_automatica_procesada,
    -> { where(evento_key: %w[pago_suplidor_cheque pago_suplidor_local_mixto], origen_type: 'PagoFactura', estado: 'procesada') },
    class_name: 'ContabilizacionAutomatica', foreign_key: :origen_id
  validate :proteger_identidad_contable, on: :update
  before_destroy :proteger_destruccion_contabilizada
  validates :total,    presence: { :message => 'El pago no esta completado.' }, numericality: { greater_than: 0, :message => 'El total del pago debe de ser mayor a 0.' }

  def marcar_revertido_apertura!
    raise ArgumentError, 'Falta la reversa registrada.' unless ReversionPagoApertura.exists?(pago_factura_id: id)
    @revirtiendo_apertura = true
    update!(estado: false)
  ensure
    @revirtiendo_apertura = false
  end

  def marcar_revertido_contable!
    raise ArgumentError, 'Falta la reversa registrada.' unless ReversionPagoContable.exists?(pago_factura_id: id)
    @revirtiendo_apertura = true
    update!(estado: false)
  ensure
    @revirtiendo_apertura = false
  end

	# =========================================================================================================================================================

  def self.models_includes
    includes = [
      {user: :documentos_de_identidad},
      {suplidor: :documentos_de_identidad},
      :tipo_factura,
      {pago_factura_detalles: [:pago_factura, :cabecera_factura]},
      :cheque,
      :aplicaciones_pago_factura_divisas,
      {tenders_pago_factura_divisas: [:divisa, :tasa_cambio, :configuracion_moneda_extranjera, :cuenta_bancaria, :cuenta_contable, :detalle_asiento_contable]},
      :reversion_pago_factura_divisa,
      :reversion_pago_apertura,
      :reversion_pago_contable,
      :pago_suplidor_local_mixto,
      :contabilizacion_automatica_procesada,
    ]
    return includes
  end

	# =========================================================================================================================================================
	def self.create_update(params, is_save=false)
    res                          = Response.new
    tipo_factura_id              = TipoFacturaManagement.get_by_key(TiposFacturasKey.pago_factura)&.id
    unless tipo_factura_id
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg('No se encontró el tipo de factura para generar el número del pago.')
      return res
    end

    PagoFactura.transaction do

			pago                       = PagoFactura.where(:id => params[:id]).first_or_create

      today_cuadre               = CuadreCaja.where({ fecha_equivalente: DateTime.now.beginning_of_day..DateTime.now.end_of_day})

      fecha_equivalente          = params[:fecha_equivalente].present? ? FechaOperativa.en_zona(params[:fecha_equivalente]) : today_cuadre.empty? ? Time.current : CabeceraFactura.calculateNextDay


      pago.user_id               = get_current_user[:id]
      pago.suplidor_id           = params[:suplidor_id]
      pago.tipo_factura_id       = tipo_factura_id
      pago.fecha_equivalente     = fecha_equivalente
      pago.numero                = SecuenciaFactura.find_secuencia(tipo_factura_id)
      pago.forma_pago            = params[:forma_pago]

			pago.valid?
      pago.errors.delete(:total)

      dependencias = [ {modelo: PagoFacturaDetalle,  key_object: 'pago_factura_detalles',  padre: pago} ]

      res = crear_actualizar_dependencias(dependencias, params) { |key_object, dependencia_data|
        pago.pago_factura_detalles = dependencia_data      if key_object == 'pago_factura_detalles'
      }

      if res.status_valid
        total_por_detalle          = pago.pago_factura_detalles.map { |item| item.deposito }
        total_calculado            = total_por_detalle.inject { |item, acu| item + acu }

        pago.total                 = total_calculado
				pago.valid?

        if pago.errors.empty? && (!is_save || (is_save && pago.save!))

          result                = updateSecuencias(tipo_factura_id)

          if result.status_valid
            res.set_data(serialize_parser(pago, {all: true}))
            action = params[:id] ? 'actualizado' : 'creado'
            res.add_msg("Pago factura #{action} correctamente.")

          else
            res.add_msgs(result.get_msgs.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end

        else
          res.add_msgs(pago.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

      end

      transaction_rollback if !pago.errors.empty? || !res.status_valid
    end

    return res
  end

	# =========================================================================================================================================================
  def self.filtrarPagos(arg, params)
    res = Response.new(params)

    pagos = PagoFactura
    .joins('inner join pago_factura_detalles on pago_facturas.id = pago_factura_detalles.pago_factura_id')
    .joins('inner join cabecera_facturas on cabecera_facturas.id = pago_factura_detalles.cabecera_factura_id')
    .joins('inner join suplidores on suplidores.id = pago_facturas.suplidor_id')
    .where("lower(pago_facturas.numero || ' ' || suplidores.nombre || ' ' || cabecera_facturas.numero_comprobante) LIKE lower(?) AND pago_facturas.estado = ?", "%#{PagoFactura.sanitize_sql_like(arg.to_s.strip)}%", true)
    .group('pago_facturas.id')
    .order('pago_facturas.id DESC')

    if pagos.exists?
      res.set_data(pagos, {all: true}, PagoFactura.models_includes)
    else
      cantidad_registros = PagoFactura.where({estado: true}).count
      res.add_msg(cantidad_registros == 0 ? 'No existen pagos de facturas registrados.' : 'No existen pagos de facturas con las especificaciones introducidas.')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

  # ===================================================================================================================================================

  def self.puedeAnular(params)
    res                 = Response.new
    last_cuadre         = CuadreCaja.all.last

    last_pago           = PagoFacturaDetalle.get_last_pago_by_cabecera_factura(params[:id])
    pago_id             = params[:tipo] === 'by_factura' ? last_pago.pago_factura_id : params[:id]
    @pago_a_anular      = PagoFactura.find_by_id(pago_id)

    if !@pago_a_anular.nil?
      if @pago_a_anular.contabilizado_con_cheque?
        res.add_msg('Este pago tiene un asiento contable o cheque asociado; no se permite la anulación física. Use el flujo de reverso contable append-only.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
      if last_cuadre.nil? || comparar_fecha(@pago_a_anular.fecha_equivalente.to_s, last_cuadre[:created_at].to_s, '>=')

        if params[:tipo] === 'by_factura'
          if last_pago.nil? || (!last_pago.nil? && !last_pago.is_ultimo)
            res.add_msg('Solo puede anular el último pago realizado a esta factura.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end
        elsif params[:tipo] === 'by_id'
          unless @pago_a_anular.pago_factura_detalles.all? { |detalle| detalle.is_ultimo }
            res.add_msg('Solo puede anular el último pago realizado a una factura, este pago contiene una o varias facturas que tienen pagos mas recientes.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end
        end

      else
        res.add_msg('El pago no puede ser anulado, por que no es del dia de hoy.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    else
      res.add_msg('Error buscando el pago de ingreso solicitado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ===================================================================================================================================================

	def self.revertirPago(params)
    res                   = Response.new
    PagoFactura.transaction do

      res_valid           = PagoFactura.puedeAnular(params)
      if res_valid.status_valid
        res_valid         = @pago_a_anular.procesoRevertirPago

        if res_valid.status_valid && @pago_a_anular.destroy
          msg             = params[:tipo] === 'by_factura' ? 'Ultima transacción revertida correctamente.' : 'Pago de factura anulado correctamente.'
          res.add_msg(msg)
        else
          res.add_msgs(res_valid.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

      else
        res.add_msgs(res_valid.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      transaction_rollback unless res.status_valid
    end

    return res
  end

  # ===================================================================================================================================================

	def procesoRevertirPago
    res_valid     = Response.new

    self.pago_factura_detalles.each  do |item|
      res_temp    = PagoFactura.revertirPagoDetalle(item, self)
      return res_temp unless res_temp.status_valid
    end

    return res_valid
  end

  # ===================================================================================================================================================

	def self.revertirPagoDetalle(detalle, recibo)
    res = Response.new

    cabecera_factura = detalle.cabecera_factura

    obj                       = { balance: detalle['balance_anterior_factura'] }
    obj['fecha_completada']   = nil   if cabecera_factura.fecha_completada
    obj['pagada']             = false if cabecera_factura.pagada

    unless cabecera_factura.update(obj)
      res.add_msgs(cabecera_factura.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  def contabilizado_con_cheque?
    cheque&.persisted? || pago_suplidor_local_mixto&.persisted? || contabilizacion_automatica_procesada&.persisted?
  end

  def tiene_snapshot_cxp_fx?
    aplicaciones_pago_factura_divisas.exists? || tenders_pago_factura_divisas.exists? ||
      partidas_cuentas_pagar_divisas.exists? || reversion_pago_factura_divisa.present?
  end

  private

  def proteger_identidad_contable
    return if @revirtiendo_apertura && (changes_to_save.keys - %w[estado updated_at]).empty? && !estado
    if tiene_snapshot_cxp_fx?
      errors.add(:base, 'El pago tiene snapshots CxP FX inmutables; no se puede editar.')
      throw(:abort)
    end
    return unless contabilizado_con_cheque?
    return if (changes.keys - %w[updated_at]).empty?

    errors.add(:base, 'El pago tiene un asiento y cheque contabilizados; no se puede editar. Use el flujo de reverso append-only.')
  end

  def proteger_destruccion_contabilizada
    if tiene_snapshot_cxp_fx?
      errors.add(:base, 'El pago tiene snapshots CxP FX append-only y no se puede eliminar físicamente.')
      throw(:abort)
    end
    return unless contabilizado_con_cheque?

    errors.add(:base, 'El pago tiene un asiento o cheque vinculado y no se puede eliminar físicamente.')
    throw(:abort)
  end

  # ===================================================================================================================================================
end
