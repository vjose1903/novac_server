class FacturaAplicada < ApplicationRecord
  belongs_to :nota
  belongs_to :cabecera_factura
  belongs_to :tipo_factura
  has_many :detalles_facturas_notas, dependent: :destroy

  before_validation :proteger_contra_nota_credito_con_cxp_fx_activa, on: :create
  before_validation :proteger_origen_tarjeta, on: :create
  before_save :proteger_nota_electronica_local
  before_destroy :proteger_nota_electronica_local

  def proteger_nota_electronica_local
    return unless nota_id && ReservaNotaCreditoElectronicaLocal.exists?(nota_id: nota_id)

    errors.add(:base, 'La aplicación pertenece a una nota electrónica histórica.')
    throw :abort
  end

  def proteger_origen_tarjeta
    tipos_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i)
    return unless tipos_credito.include?(tipo_factura_id.to_i)

    LiquidacionTarjeta.bloquear_origen!('CabeceraFactura', cabecera_factura_id) if cabecera_factura_id
    RetencionAplicadaContable.bloquear_documento!(cabecera_factura_id) if cabecera_factura_id
    if cabecera_factura_id && AjusteCobroContable.activas.exists?(cabecera_factura_id: cabecera_factura_id)
      errors.add(:base, 'La factura tiene descuentos financieros aplicados; reviértalos antes de emitir la nota.')
    end
    if cabecera_factura_id && AplicacionAnticipoContable.where(cabecera_factura_id: cabecera_factura_id)
        .where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id)).exists?
      errors.add(:base, 'La factura tiene anticipos aplicados; reviértalos antes de emitir la nota.')
    end
  rescue ArgumentError => error
    errors.add(:base, error.message)
  end



  def self.models_includes
    includes = [
      { nota: [{user: :documentos_de_identidad}, {cliente: :documentos_de_identidad}, :tipo_factura, :facturas_aplicadas, :detalles_facturas_notas] },
      { cabecera_factura: [:document_reference_as_origin, :document_reference_as_referenced] },
      { detalles_facturas_notas: [:articulo, :detalle_factura] }
    ]
    return includes
  end

  def self.crear_factura_aplicada(params, padre, is_save=false)
    res = Response.new

    factura_aplicada                             = FacturaAplicada.new

    factura_aplicada.cabecera_factura_id         = params[:cabecera_factura_id]
    factura_aplicada.total                       = params[:total]
    factura_aplicada.tipo_factura_id             = padre.tipo_factura_id

    factura_aplicada.valid?

    factura_aplicada.errors.delete(:nota) if !is_save


    dependencias                                 = [ {modelo: DetalleFacturaNota, key_object: "detalles_facturas_notas", padre: padre} ]

    res_proceso = crear_actualizar_dependencias(dependencias, params) { |key_object, dependencia_data|
      factura_aplicada.detalles_facturas_notas   = dependencia_data if key_object == 'detalles_facturas_notas'
    }

    if res_proceso && res_proceso.status_valid && factura_aplicada.errors.empty? && (!is_save || (is_save && factura_aplicada.save!))
      res.set_data(factura_aplicada)
    else
      res.add_msgs(res_proceso.get_msgs.to_a) if res_proceso
      res.add_msgs(factura_aplicada.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  #  --------------------------------------------------------------------------------------------------------------------------------
  def procesos_facturas_aplicadas(params, nota)
    res                = Response.new
    res_valid          = CabeceraFactura.agregar_nota_a_cabecera_factura(params, nota)

    unless res_valid.status_valid
      res.add_msgs(res_valid.get_msgs.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  #  --------------------------------------------------------------------------------------------------------------------------------

  def self.validar_e_inicializar(items, padre)
    res_valid  = Response.new
    array_valid=[]

    items.each do |item|
      res_temp = self.crear_factura_aplicada(item, padre, !item[:id].nil?)

      if res_temp.status_valid
        array_valid.push(res_temp.get_data)
      else
        return res_temp
      end
    end

    res_valid.set_data array_valid
    return res_valid
  end



  # ===================================================================================================================================================
  def self.get_cantidad_devueltos(params)
    res                = Response.new

    facturas_aplicadas = {}
    ids                = params[:ids].to_s.split(",").map(&:to_i)
    tipos_nota_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
    facturas = FacturaAplicada.where(cabecera_factura_id: ids).joins(:nota)
      .where(notas: { estado: true, tipo_factura_id: tipos_nota_credito })
      .includes(FacturaAplicada.models_includes)


    facturas.each do |fact_aplicada|
      facturas_aplicadas[fact_aplicada.cabecera_factura_id] = { :detalles => {} } if facturas_aplicadas[fact_aplicada.cabecera_factura_id].nil?

      arrayDetalle = fact_aplicada.detalles_facturas_notas

      arrayDetalle.each do |detalle|
        facturas_aplicadas[fact_aplicada.cabecera_factura_id][:detalles][detalle.detalle_factura_id] = 0 unless facturas_aplicadas[fact_aplicada.cabecera_factura_id][:detalles][detalle.detalle_factura_id]
        facturas_aplicadas[fact_aplicada.cabecera_factura_id][:detalles][detalle.detalle_factura_id] += detalle.cantidad_en_unidades.to_d.to_f
      end
    end

    if ActiveModel::Type::Boolean.new.cast(params[:incluir_capacidades_faltantes])
      Inventario::CapacidadesFaltantesNotaCredito.call(ids).each do |factura_id, capacidades|
        facturas_aplicadas[factura_id] ||= { detalles: {} }
        facturas_aplicadas[factura_id][:capacidades_faltantes] = capacidades
      end
    end

    res.set_data(facturas_aplicadas)

    return res
  end

  # ===================================================================================================================================================
  def tipo_nota
    return TiposNotas.get_tipo(self.tipo_factura_id)
  end

  def fecha_equivalente
    return self.nota.fecha_equivalente
  end

  private

  def proteger_contra_nota_credito_con_cxp_fx_activa
    tipos_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i)
    return unless tipos_credito.include?(tipo_factura_id.to_i) && cabecera_factura_id.present?

    Contabilidad::AdvisoryLock.acquire!('cxp-fx-transactions')
    factura = CabeceraFactura.lock.find_by(id: cabecera_factura_id)
    return unless factura&.tipo.to_s.casecmp('compra').zero? && factura.divisa&.is_principal == false

    Contabilidad::AdvisoryLock.acquire!("cxp-fx-factura:#{factura.id}")
    reversadas = PartidaCuentaPagarDivisa.where(evento: 'reversa').select(:partida_origen_id)
    pago_pendiente = PartidaCuentaPagarDivisa.where(cabecera_factura_id: factura.id, evento: 'pago')
      .where.not(id: reversadas).exists?
    errors.add(:cabecera_factura, 'no admite notas de crédito mientras exista un pago FX CxP sin reversar.') if pago_pendiente
  end
end
