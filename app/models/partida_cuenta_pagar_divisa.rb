require 'bigdecimal'

class PartidaCuentaPagarDivisa < ApplicationRecord
  self.table_name = 'partidas_cuentas_pagar_divisas'

  belongs_to :cabecera_factura
  belongs_to :suplidor
  belongs_to :divisa
  belongs_to :tasa_cambio
  belongs_to :detalle_asiento_contable

  validates :evento, inclusion: { in: ['factura'] }
  validates :lado, inclusion: { in: ['credito'] }
  validates :fuente_tasa, inclusion: { in: ['tasa_cambio_por_fecha'] }
  validates :divisa_codigo_snapshot, :idempotency_key, :fecha_operacion, :fecha_tasa, presence: true
  validates :idempotency_key, uniqueness: true
  validates :revision, numericality: { only_integer: true, greater_than: 0 },
    uniqueness: { scope: %i[cabecera_factura_id evento] }
  validates :importe_divisa, :tasa_aplicada, :importe_funcional,
    numericality: { greater_than: 0 }

  validate :snapshot_compra_coincide
  validate :linea_cxp_coincide
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def snapshot_compra_coincide
    factura = cabecera_factura
    valido = factura&.tipo.to_s.casecmp('compra').zero? &&
      factura.condicion.to_s.casecmp('crédito').zero? &&
      factura.suplidor_id.to_s == suplidor_id.to_s &&
      factura.divisa_id.to_s == divisa_id.to_s &&
      factura.tasa_cambio_id.to_s == tasa_cambio_id.to_s &&
      factura.divisa_codigo_snapshot.to_s == divisa_codigo_snapshot.to_s &&
      factura.fecha_equivalente&.to_date == fecha_operacion&.to_date &&
      factura.tasa_fecha_aplicada&.to_date == fecha_tasa&.to_date &&
      decimal(factura.tasa_aplicada, 10) == decimal(tasa_aplicada, 10) &&
      decimal(factura.total_factura, 6) == decimal(importe_divisa, 6) &&
      divisa&.is_principal == false &&
      divisa_id.to_s == factura.divisa_id.to_s && tasa_cambio_id.to_s == factura.tasa_cambio_id.to_s &&
      (decimal(importe_divisa, 6) * decimal(tasa_aplicada, 10)).round(6, BigDecimal::ROUND_HALF_UP) ==
        decimal(importe_funcional, 6)

    errors.add(:base, 'La partida CxP FX no coincide con el snapshot histórico de la factura de compra.') unless valido
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La partida CxP FX no contiene un snapshot monetario válido.')
  end

  def linea_cxp_coincide
    detalle = detalle_asiento_contable
    asiento = detalle&.cabeza_asiento_contable
    contabilizacion = ContabilizacionAutomatica.find_by(
      cabeza_asiento_contable_id: asiento&.id,
      evento_key: 'factura_compra_credito_extranjera',
      origen_type: 'CabeceraFactura',
      origen_id: cabecera_factura_id,
      estado: 'procesada'
    )
    es_linea = detalle&.rol_contable.to_s == 'cuenta_por_pagar' &&
      asiento&.estado == true && asiento&.is_validated == true &&
      detalle.origen_type == 'CabeceraFactura' && detalle.origen_id.to_s == cabecera_factura_id.to_s &&
      detalle.tercero_type == 'Suplidor' && detalle.tercero_id.to_s == suplidor_id.to_s &&
      detalle.cuenta_contable_auxiliar&.estado && contabilizacion.present? &&
      decimal(detalle.valor_credito, 6) == decimal(importe_funcional, 6) &&
      decimal(detalle.valor_debito, 6).zero?

    errors.add(:detalle_asiento_contable, 'debe ser el único crédito de CxP procesado de la factura por su valor funcional.') unless es_linea
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:detalle_asiento_contable, 'no contiene un crédito CxP válido.')
  end

  def decimal(value, scale)
    raise ArgumentError if value.blank?

    BigDecimal(value.to_s).round(scale, BigDecimal::ROUND_HALF_UP)
  end

  def rechazar_mutacion
    errors.add(:base, 'Las partidas CxP FX son append-only; registre un evento compensatorio.')
    throw(:abort)
  end
end
