class DistribucionTenderAplicacionDivisa < ApplicationRecord
  self.table_name = 'distribuciones_tenders_aplicaciones_divisas'

  belongs_to :recibos_ingreso
  belongs_to :tender_recibo_divisa
  belongs_to :aplicacion_recibo_divisa

  validates :divisa_codigo_snapshot, :idempotency_key, presence: true
  validates :idempotency_key, uniqueness: true
  validates :tender_recibo_divisa_id, uniqueness: { scope: :aplicacion_recibo_divisa_id }
  validates :importe_tender_divisa, :importe_aplicado_divisa,
    :importe_funcional_recibido, :importe_funcional_liberado,
    numericality: { greater_than: 0 }

  validate :tender_y_aplicacion_pertenecen_al_mismo_recibo
  validate :snapshot_misma_divisa
  validate :importes_valorizados_coinciden
  validate :no_excede_los_saldos_de_tender_o_aplicacion
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def tender_y_aplicacion_pertenecen_al_mismo_recibo
    return unless recibos_ingreso && tender_recibo_divisa && aplicacion_recibo_divisa

    errors.add(:recibos_ingreso, 'debe ser el recibo del tender y de la aplicación.') unless
      tender_recibo_divisa.recibos_ingreso_id == recibos_ingreso_id &&
        aplicacion_recibo_divisa.recibos_ingreso_id == recibos_ingreso_id
  end

  def snapshot_misma_divisa
    return unless tender_recibo_divisa && aplicacion_recibo_divisa

    coincide = tender_recibo_divisa.divisa_id == aplicacion_recibo_divisa.divisa_id &&
      tender_recibo_divisa.divisa_codigo_snapshot.to_s == aplicacion_recibo_divisa.divisa_codigo_snapshot.to_s &&
      divisa_codigo_snapshot.to_s == tender_recibo_divisa.divisa_codigo_snapshot.to_s
    errors.add(:base, 'La primera distribución de cobro FX solo admite tender y aplicación en la misma divisa.') unless coincide

    factura = aplicacion_recibo_divisa.cabecera_factura
    partida = aplicacion_recibo_divisa.partida_cuenta_cobrar_divisa
    moneda_funcional_coincide = factura && partida &&
      tender_recibo_divisa.divisa_funcional_id == factura.divisa_funcional_id &&
      tender_recibo_divisa.divisa_funcional_codigo_snapshot.to_s == factura.divisa_funcional_codigo_snapshot.to_s &&
      partida.cabecera_factura&.divisa_funcional_id == factura.divisa_funcional_id &&
      partida.cabecera_factura&.divisa_funcional_codigo_snapshot.to_s == factura.divisa_funcional_codigo_snapshot.to_s
    errors.add(:base, 'La divisa funcional del tender debe coincidir con el snapshot funcional de factura y CxC.') unless moneda_funcional_coincide
  end

  def importes_valorizados_coinciden
    return unless tender_recibo_divisa && aplicacion_recibo_divisa
    return if importe_tender_divisa.blank? || importe_aplicado_divisa.blank?

    previo_tender = self.class.where(tender_recibo_divisa_id: tender_recibo_divisa_id)
    previo_aplicacion = self.class.where(aplicacion_recibo_divisa_id: aplicacion_recibo_divisa_id)
    if persisted?
      previo_tender = previo_tender.where.not(id: id)
      previo_aplicacion = previo_aplicacion.where.not(id: id)
    end
    recibido = if previo_tender.sum(:importe_tender_divisa).to_d + importe_tender_divisa.to_d == tender_recibo_divisa.importe_divisa
      tender_recibo_divisa.importe_funcional - previo_tender.sum(:importe_funcional_recibido).to_d
    else
      (importe_tender_divisa.to_d * tender_recibo_divisa.tasa_aplicada).round(6, BigDecimal::ROUND_HALF_UP)
    end
    aplicado = if previo_aplicacion.sum(:importe_aplicado_divisa).to_d + importe_aplicado_divisa.to_d == aplicacion_recibo_divisa.importe_aplicado_divisa
      aplicacion_recibo_divisa.importe_funcional_liberado - previo_aplicacion.sum(:importe_funcional_liberado).to_d
    else
      (importe_aplicado_divisa.to_d * aplicacion_recibo_divisa.tasa_carrying_aplicada).round(6, BigDecimal::ROUND_HALF_UP)
    end
    errors.add(:importe_tender_divisa, 'debe ser igual al importe aplicado cuando tender y factura comparten divisa.') unless
      decimales_iguales?(importe_tender_divisa, importe_aplicado_divisa)
    errors.add(:importe_funcional_recibido, 'no coincide con el tender convertido a moneda funcional.') unless
      decimales_iguales?(importe_funcional_recibido, recibido)
    errors.add(:importe_funcional_liberado, 'no coincide con el valor funcional liberado de CxC.') unless
      decimales_iguales?(importe_funcional_liberado, aplicado)
  rescue ArgumentError, TypeError
    errors.add(:base, 'La distribución contiene un importe no decimal.')
  end

  def no_excede_los_saldos_de_tender_o_aplicacion
    return unless tender_recibo_divisa && aplicacion_recibo_divisa && importe_tender_divisa.present? && importe_aplicado_divisa.present?

    distribuido_tender = distribuciones_para(:tender_recibo_divisa_id, tender_recibo_divisa_id, :importe_tender_divisa)
    distribuido_aplicacion = distribuciones_para(:aplicacion_recibo_divisa_id, aplicacion_recibo_divisa_id, :importe_aplicado_divisa)
    disponible_tender = BigDecimal(tender_recibo_divisa.importe_divisa.to_s)
    disponible_aplicacion = BigDecimal(aplicacion_recibo_divisa.importe_aplicado_divisa.to_s)
    errors.add(:importe_tender_divisa, 'supera el importe del tender disponible.') if distribuido_tender > disponible_tender
    errors.add(:importe_aplicado_divisa, 'supera el importe pendiente de la aplicación.') if distribuido_aplicacion > disponible_aplicacion
  end

  def distribuciones_para(clave, id, campo)
    scope = self.class.where(clave => id)
    scope = scope.where.not(id: self.id) if persisted?
    BigDecimal(scope.sum(campo).to_s) + BigDecimal(public_send(campo).to_s)
  end

  def decimales_iguales?(a, b)
    BigDecimal(a.to_s).round(6, BigDecimal::ROUND_HALF_UP) == BigDecimal(b.to_s).round(6, BigDecimal::ROUND_HALF_UP)
  end

  def rechazar_mutacion
    errors.add(:base, 'Las distribuciones de tenders FX son append-only; registre una distribución compensatoria.')
    throw(:abort)
  end
end
