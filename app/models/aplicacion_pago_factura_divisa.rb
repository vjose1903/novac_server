require 'bigdecimal'
require 'digest'

class AplicacionPagoFacturaDivisa < ApplicationRecord
  self.table_name = 'aplicaciones_pago_factura_divisas'

  belongs_to :pago_factura_detalle
  belongs_to :pago_factura
  belongs_to :cabecera_factura
  belongs_to :suplidor
  belongs_to :divisa
  belongs_to :partida_cuenta_pagar_divisa
  has_one :partida_pago, -> { where(evento: 'pago') },
    class_name: 'PartidaCuentaPagarDivisa', foreign_key: :aplicacion_pago_factura_divisa_id,
    dependent: :restrict_with_error
  has_many :partidas_reversa, -> { where(evento: 'reversa') },
    class_name: 'PartidaCuentaPagarDivisa', foreign_key: :aplicacion_pago_factura_divisa_id,
    dependent: :restrict_with_error

  validates :divisa_codigo_snapshot, :fecha_operacion, :idempotency_key, :request_key, :request_fingerprint, presence: true
  validates :pago_factura_detalle_id, uniqueness: true
  validates :importe_aplicado_divisa, :tasa_carrying_aplicada, :importe_funcional_liberado,
    numericality: { greater_than: 0 }

  before_validation :derivar_idempotency_key
  validate :pago_detalle_factura_suplidor_y_moneda_coinciden
  validate :importe_aplicado_coincide_con_detalle
  validate :fecha_y_carrying_coinciden_con_origen
  validate :valor_funcional_liberado_coincide
  validate :saldo_original_suficiente
  validate :request_key_fingerprint_coinciden
  validate :persistencia_cxp_fx_pago_bloqueada
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def pago_detalle_factura_suplidor_y_moneda_coinciden
    return unless pago_factura_detalle && pago_factura && cabecera_factura && suplidor && divisa

    errors.add(:pago_factura_detalle, 'debe pertenecer al pago registrado.') unless
      pago_factura_detalle.pago_factura_id == pago_factura_id
    errors.add(:cabecera_factura, 'debe coincidir con la factura aplicada en el detalle del pago.') unless
      pago_factura_detalle.cabecera_factura_id == cabecera_factura_id
    errors.add(:suplidor, 'debe coincidir con el suplidor del pago y de la factura.') unless
      pago_factura.suplidor_id == suplidor_id && cabecera_factura.suplidor_id == suplidor_id
    errors.add(:divisa, 'debe coincidir con el snapshot de la factura extranjera.') unless
      cabecera_factura.divisa_id == divisa_id && cabecera_factura.divisa_codigo_snapshot.to_s == divisa_codigo_snapshot.to_s
    errors.add(:divisa, 'la factura aplicada debe estar en moneda extranjera.') if divisa.is_principal == true
  end

  def importe_aplicado_coincide_con_detalle
    return unless pago_factura_detalle && importe_aplicado_divisa.present? && pago_factura_detalle.deposito.present?

    esperado = decimal(pago_factura_detalle.deposito, 6)
    registrado = decimal(importe_aplicado_divisa, 6)
    errors.add(:importe_aplicado_divisa, 'debe coincidir con el importe del detalle de pago FX.') unless esperado == registrado
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:importe_aplicado_divisa, 'no tiene un valor decimal válido.')
  end

  def fecha_y_carrying_coinciden_con_origen
    partida = partida_cuenta_pagar_divisa
    return unless partida && pago_factura && cabecera_factura

    errors.add(:partida_cuenta_pagar_divisa, 'debe ser la partida inicial de la factura aplicada.') unless
      partida.origen_inicial_coincide? && partida.lado == 'credito' && partida.cabecera_factura_id == cabecera_factura_id
    errors.add(:fecha_operacion, 'debe coincidir con la fecha efectiva del pago.') unless
      pago_factura.fecha_equivalente&.to_date == fecha_operacion&.to_date
    saldo_divisa, saldo_funcional = saldos_abiertos
    return errors.add(:base, 'El saldo histórico de CxP debe ser positivo.') unless saldo_divisa.positive? && saldo_funcional.positive?
    carrying = (saldo_funcional / saldo_divisa).round(10, BigDecimal::ROUND_HALF_UP)
    errors.add(:tasa_carrying_aplicada, 'debe reflejar el saldo funcional abierto de CxP.') unless
      decimal(tasa_carrying_aplicada, 10) == carrying
    errors.add(:partida_cuenta_pagar_divisa, 'debe conservar divisa y código de la partida inicial.') unless
      partida.divisa_id == divisa_id && partida.divisa_codigo_snapshot.to_s == divisa_codigo_snapshot.to_s
  rescue ArgumentError, TypeError, FloatDomainError, ZeroDivisionError
    errors.add(:tasa_carrying_aplicada, 'no puede calcularse desde el snapshot de CxP inicial.')
  end

  def valor_funcional_liberado_coincide
    return if importe_aplicado_divisa.blank? || tasa_carrying_aplicada.blank? || importe_funcional_liberado.blank?

    if liquida_saldo_restante
      _saldo_divisa, saldo_funcional = saldos_abiertos
      calculado = saldo_funcional
      errors.add(:importe_aplicado_divisa, 'debe liquidar exactamente el saldo extranjero restante cuando se marca la liquidación final.') unless
        decimal(importe_aplicado_divisa, 6) == _saldo_divisa
    else
      calculado = (decimal(importe_aplicado_divisa, 6) * decimal(tasa_carrying_aplicada, 10)).round(6, BigDecimal::ROUND_HALF_UP)
    end
    errors.add(:importe_funcional_liberado, 'debe coincidir con el carrying histórico o con el residual final cuando se liquida el saldo restante.') unless
      calculado == decimal(importe_funcional_liberado, 6)
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:importe_funcional_liberado, 'no tiene un valor decimal válido.')
  end

  def saldo_original_suficiente
    origen = partida_cuenta_pagar_divisa
    return unless origen&.origen_inicial_coincide? && importe_aplicado_divisa.present? && importe_funcional_liberado.present?

    saldo_divisa, saldo_funcional = saldos_abiertos
    errors.add(:importe_aplicado_divisa, 'no puede exceder el saldo extranjero abierto de la factura.') if
      decimal(importe_aplicado_divisa, 6) > saldo_divisa
    errors.add(:importe_funcional_liberado, 'no puede exceder el valor funcional abierto de la factura.') if
      decimal(importe_funcional_liberado, 6) > saldo_funcional
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:base, 'No se pudo validar el saldo CxP FX histórico de la factura.')
  end

  def decimal(value, scale)
    BigDecimal(value.to_s).round(scale, BigDecimal::ROUND_HALF_UP)
  end

  def request_key_fingerprint_coinciden
    return if pago_factura_id.blank? || request_key.blank? || request_fingerprint.blank?

    misma_solicitud = self.class.where(pago_factura_id: pago_factura_id, request_key: request_key).where.not(id: id)
    if misma_solicitud.where.not(request_fingerprint: request_fingerprint).exists?
      errors.add(:request_key, 'ya fue utilizado con una carga distinta para este pago.')
    elsif misma_solicitud.exists?(pago_factura_detalle_id: pago_factura_detalle_id)
      errors.add(:request_key, 'ya fue registrado para este detalle; el servicio debe devolver el evento existente.')
    end
  end

  def derivar_idempotency_key
    return if request_key.blank? || pago_factura_id.blank? || pago_factura_detalle_id.blank?

    self.idempotency_key = Digest::SHA256.hexdigest([pago_factura_id, pago_factura_detalle_id, request_key].join(':'))
  end

  def saldos_abiertos
    origen = partida_cuenta_pagar_divisa
    movimientos = PartidaCuentaPagarDivisa.where(cabecera_factura_id: origen.cabecera_factura_id)
      .where.not(evento: %w[factura apertura]).to_a
    saldo = movimientos.each_with_object({
      divisa: decimal(origen.importe_divisa, 6), funcional: decimal(origen.importe_funcional, 6)
    }) do |partida, acumulado|
      signo = partida.lado == 'credito' ? BigDecimal('1') : BigDecimal('-1')
      acumulado[:divisa] += signo * decimal(partida.importe_divisa, 6)
      acumulado[:funcional] += signo * decimal(partida.importe_funcional, 6)
    end
    saldo_divisa = saldo[:divisa]
    saldo_funcional = saldo[:funcional]
    [saldo_divisa, saldo_funcional]
  end

  def rechazar_mutacion
    errors.add(:base, 'Los snapshots de aplicación CxP FX son append-only; registre una reversa compensatoria.')
    throw(:abort)
  end

  def persistencia_cxp_fx_pago_bloqueada
    return if Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS

    errors.add(:base, 'Las aplicaciones de pago CxP FX permanecen bloqueadas hasta completar la revisión integral del circuito.')
  end
end
