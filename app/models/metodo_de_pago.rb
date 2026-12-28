class MetodoDePago < ApplicationRecord
  self.table_name = 'metodo_de_pago'

  FORMAS_PERMITIDAS = %w[Efectivo Cheque Tarjeta Transferencia].freeze

  belongs_to :metodo_de_pago_able, polymorphic: true
  has_one :tender_recibo_divisa, class_name: 'TenderReciboDivisa', dependent: :restrict_with_error
  has_one :tender_pago_factura_divisa, class_name: 'TenderPagoFacturaDivisa', dependent: :restrict_with_error

  validates :forma_pago, inclusion: { in: FORMAS_PERMITIDAS }
  validates :monto, numericality: { greater_than_or_equal_to: 0 }
  before_update :proteger_tender_fx
  before_destroy :proteger_tender_fx
  before_create :proteger_alta_pago_mixto
  before_create :proteger_origen_liquidacion_tarjeta
  before_update :proteger_origen_liquidacion_tarjeta
  before_destroy :proteger_origen_liquidacion_tarjeta
  before_update :proteger_reconocimiento_venta_contado
  before_destroy :proteger_reconocimiento_venta_contado
  before_create :proteger_alta_reconocimiento_venta_contado

  def self.normalizar(pagos, total, forma_pago_legacy)
    source = Array(pagos).presence || [{ forma_pago: forma_pago_legacy, monto: total }]
    lineas = source.map do |pago|
      forma_pago = pago[:forma_pago] || pago['forma_pago']
      monto = BigDecimal((pago[:monto] || pago['monto'] || 0).to_s).round(2)
      raise ArgumentError, 'La forma de pago no es válida.' unless FORMAS_PERMITIDAS.include?(forma_pago)
      raise ArgumentError, 'El monto de cada forma de pago debe ser mayor o igual a cero.' if monto.negative?

      metadata_fx = %i[divisa_id tasa_aplicada tasa_cambio_id cuenta_bancaria_id].each_with_object({}) do |campo, attrs|
        valor = pago[campo] || pago[campo.to_s]
        attrs[campo] = valor if valor.present?
      end
      { forma_pago: forma_pago, monto: monto }.merge(metadata_fx)
    end
    raise ArgumentError, 'Debe indicar al menos una forma de pago.' if lineas.empty?
    total_documento = BigDecimal(total.to_s).round(2)
    total_pagado = lineas.sum { |pago| pago[:monto] }
    total_tarjeta = lineas.select { |pago| pago[:forma_pago] == 'Tarjeta' }.sum { |pago| pago[:monto] }
    tiene_otro_metodo = lineas.any? { |pago| pago[:forma_pago] != 'Tarjeta' }

    raise ArgumentError, 'La suma de las formas de pago no puede ser menor que el total del documento.' if total_pagado < total_documento
    if total_tarjeta > total_documento
      raise ArgumentError, 'El monto pagado con tarjeta no puede superar el total del documento.'
    end
    if total_pagado > total_documento && !tiene_otro_metodo
      raise ArgumentError, 'La devuelta debe corresponder a un método de pago distinto a tarjeta.'
    end

    lineas
  end

  def self.resumen(lineas)
    lineas.map { |pago| pago[:forma_pago] }.uniq.one? ? lineas.first[:forma_pago] : 'Mixto'
  end

  private

  def proteger_alta_reconocimiento_venta_contado
    return unless metodo_de_pago_able_type == 'CabeceraFactura'
    return unless ReconocimientoVentaElectronica.exists?(cabecera_factura_id: metodo_de_pago_able_id)

    errors.add(:base, 'La venta conserva pagos históricos de reconocimiento electrónico.')
    throw(:abort)
  end

  def proteger_reconocimiento_venta_contado
    return unless metodo_de_pago_able_type_in_database == 'CabeceraFactura'
    return unless ReconocimientoVentaElectronica.exists?(cabecera_factura_id: metodo_de_pago_able_id_in_database)

    errors.add(:base, 'El pago conserva evidencia del reconocimiento electrónico.')
    throw(:abort)
  end

  def proteger_origen_liquidacion_tarjeta
    tipo = persisted? ? metodo_de_pago_able_type_in_database : metodo_de_pago_able_type
    origen_id = persisted? ? metodo_de_pago_able_id_in_database : metodo_de_pago_able_id
    return unless %w[CabeceraFactura RecibosIngreso].include?(tipo) && origen_id

    LiquidacionTarjeta.bloquear_origen!(tipo, origen_id)
  rescue ArgumentError => error
    errors.add(:base, error.message)
    throw(:abort)
  end

  def proteger_alta_pago_mixto
    return unless metodo_de_pago_able_type == 'PagoFactura' && PagoSuplidorLocalMixto.exists?(pago_factura_id: metodo_de_pago_able_id)

    errors.add(:base, 'Los medios del pago mixto contabilizado son inmutables.')
    throw(:abort)
  end

  def proteger_tender_fx
    mixto = metodo_de_pago_able_type_in_database == 'PagoFactura' &&
      PagoSuplidorLocalMixto.exists?(pago_factura_id: metodo_de_pago_able_id_in_database)
    return unless mixto || TenderReciboDivisa.exists?(metodo_de_pago_id: id) || TenderPagoFacturaDivisa.exists?(metodo_de_pago_id: id)

    errors.add(:base, 'El método de pago tiene evidencia contable inmutable y no se puede editar ni eliminar.')
    throw(:abort)
  end

  public

  def self.contado_en_efectivo_completo?(pagos, total_documento)
    lineas = Array(pagos)
    return false unless todos_en_efectivo?(lineas)

    total_coincide?(lineas, total_documento)
  end

  def self.todos_en_efectivo?(pagos)
    lineas = Array(pagos)
    !lineas.empty? && lineas.all? { |pago| valor(pago, :forma_pago) == 'Efectivo' }
  end

  def self.total_coincide?(pagos, total_documento)
    lineas = Array(pagos)
    total_pagado = lineas.sum { |pago| BigDecimal(valor(pago, :monto).to_s) }.round(2)
    BigDecimal(total_documento.to_s).round(2) == total_pagado
  rescue ArgumentError, TypeError
    false
  end

  def self.valor(pago, key)
    return pago[key] || pago[key.to_s] if pago.is_a?(Hash) || pago.respond_to?(:to_unsafe_h)
    return pago.public_send(key) if pago.respond_to?(key)

    nil
  end

  def self.reemplazar!(documento, lineas)
    documento.metodos_de_pago.destroy_all
    lineas.map do |pago|
      documento.metodos_de_pago.create!(forma_pago: valor(pago, :forma_pago), monto: valor(pago, :monto))
    end
  end
end
