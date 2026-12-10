require 'bigdecimal'

class ReversionPagoFacturaDivisa < ApplicationRecord
  self.table_name = 'reversiones_pago_factura_divisas'

  belongs_to :pago_factura
  belongs_to :contabilizacion_automatica_original, class_name: 'ContabilizacionAutomatica'
  belongs_to :contabilizacion_automatica_reversa, class_name: 'ContabilizacionAutomatica'
  belongs_to :cabeza_asiento_original, class_name: 'CabezaAsientoContable'
  belongs_to :cabeza_asiento_reverso, class_name: 'CabezaAsientoContable'
  belongs_to :user
  has_many :partidas_cuentas_pagar_divisas, dependent: :restrict_with_error

  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :request_key, uniqueness: true
  validates :pago_factura_id, uniqueness: true
  validates :contabilizacion_automatica_original_id, uniqueness: true
  validates :contabilizacion_automatica_reversa_id, uniqueness: true
  validates :cabeza_asiento_reverso_id, uniqueness: true

  validate :evento_original_y_reverso_procesados_coinciden
  validate :lineas_cxp_reversa_espejan_todo_el_pago
  validate :persistencia_reversa_cxp_fx_bloqueada
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

  def evento_original_y_reverso_procesados_coinciden
    original = contabilizacion_automatica_original
    reversa = contabilizacion_automatica_reversa
    valido_original = original&.estado == 'procesada' && original.evento_key == 'pago_suplidor_fx' &&
      original.origen_type == 'PagoFactura' && original.origen_id.to_s == pago_factura_id.to_s &&
      original.cabeza_asiento_contable_id.to_s == cabeza_asiento_original_id.to_s &&
      cabeza_asiento_original&.estado == true && cabeza_asiento_original&.is_validated == true
    valido_reverso = reversa&.estado == 'procesada' && reversa.evento_key == 'pago_suplidor_fx_reversa' &&
      reversa.origen_type == 'PagoFactura' && reversa.origen_id.to_s == pago_factura_id.to_s &&
      reversa.cabeza_asiento_contable_id.to_s == cabeza_asiento_reverso_id.to_s &&
      cabeza_asiento_reverso&.estado == true && cabeza_asiento_reverso&.is_validated == true
    errors.add(:contabilizacion_automatica_original, 'debe ser el posting FX procesado de este pago.') unless valido_original
    errors.add(:contabilizacion_automatica_reversa, 'debe ser el posting de reversa procesado de esta operación.') unless valido_reverso
    errors.add(:fecha_efectiva, 'debe coincidir con la fecha del asiento de reversa.') unless
      cabeza_asiento_reverso&.fecha_equivalente&.to_date == fecha_efectiva&.to_date
    errors.add(:fecha_efectiva, 'no puede preceder a la fecha del asiento original.') if
      cabeza_asiento_original&.fecha_equivalente && fecha_efectiva &&
      cabeza_asiento_original.fecha_equivalente.to_date > fecha_efectiva.to_date
  end

  def lineas_cxp_reversa_espejan_todo_el_pago
    return unless contabilizacion_automatica_original && contabilizacion_automatica_reversa

    detalles_originales = DetalleAsientoContable.where(cabeza_asiento_contable_id: cabeza_asiento_original_id).to_a
    detalles_reversos = DetalleAsientoContable.where(cabeza_asiento_contable_id: cabeza_asiento_reverso_id).to_a
    origenes_validos = (detalles_originales + detalles_reversos).all? do |linea|
      linea.origen_type == 'PagoFactura' && linea.origen_id.to_s == pago_factura_id.to_s
    end
    espejo = origenes_validos && detalles_originales.any? && detalles_originales.length == detalles_reversos.length &&
      firmas_lineas(detalles_originales, invertir_lados: true).sort_by(&:to_json) ==
        firmas_lineas(detalles_reversos).sort_by(&:to_json)
    errors.add(:cabeza_asiento_reverso, 'debe espejear todas las líneas GL del pago: lados, cuentas, roles, dimensiones e identidad de origen.') unless espejo
  end

  def firmas_lineas(lineas, invertir_lados: false)
    lineas.map do |linea|
      debito = decimal(linea.valor_debito.presence || 0, 6)
      credito = decimal(linea.valor_credito.presence || 0, 6)
      [
        linea.cuenta_contable_auxiliar_id.to_s,
        linea.cuenta_contable_control_id.to_s,
        (invertir_lados ? credito : debito).to_s('F'),
        (invertir_lados ? debito : credito).to_s('F'),
        linea.rol_contable.to_s,
        linea.tercero_type.to_s,
        linea.tercero_id.to_s,
        linea.entidad_type.to_s,
        linea.entidad_id.to_s,
        linea.cuenta_comun,
        linea.origen_type.to_s,
        linea.origen_id.to_s,
        linea.origen_detalle_type.to_s,
        linea.origen_detalle_id.to_s,
        linea.origen_detalle_snapshot.to_json
      ]
    end
  end

  def persistencia_reversa_cxp_fx_bloqueada
    return if Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS

    errors.add(:base, 'Las reversas de pago CxP FX permanecen bloqueadas hasta completar la revisión integral del circuito.')
  end

  def decimal(value, scale)
    BigDecimal(value.to_s).round(scale, BigDecimal::ROUND_HALF_UP)
  end

  def bloquear_mutacion
    errors.add(:base, 'La reversa contable de un pago FX es inmutable.')
    throw(:abort)
  end
end
