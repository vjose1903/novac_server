require 'bigdecimal'

class ReversionNotaCreditoCompra < ApplicationRecord
  self.table_name = 'reversiones_notas_credito_compras'

  belongs_to :nota_credito_compra
  belongs_to :contabilizacion_automatica_original, class_name: 'ContabilizacionAutomatica'
  belongs_to :contabilizacion_automatica_reversa, class_name: 'ContabilizacionAutomatica'
  belongs_to :cabeza_asiento_original, class_name: 'CabezaAsientoContable'
  belongs_to :cabeza_asiento_reverso, class_name: 'CabezaAsientoContable'
  belongs_to :user
  has_many :partidas_cuentas_pagar_divisas, dependent: :restrict_with_error

  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :request_key, uniqueness: true
  validates :nota_credito_compra_id, uniqueness: true
  validates :contabilizacion_automatica_original_id, uniqueness: true
  validates :contabilizacion_automatica_reversa_id, uniqueness: true
  validates :cabeza_asiento_reverso_id, uniqueness: true

  validate :eventos_procesados_coinciden
  validate :asiento_reverso_espeja_todo_el_posting
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def eventos_procesados_coinciden
    original = contabilizacion_automatica_original
    reversa = contabilizacion_automatica_reversa
    valido_original = original&.estado == 'procesada' && %w[nota_credito_compra_fx nota_credito_compra_local].include?(original.evento_key) &&
      original.origen_type == 'NotaCreditoCompra' && original.origen_id.to_s == nota_credito_compra_id.to_s &&
      original.cabeza_asiento_contable_id.to_s == cabeza_asiento_original_id.to_s &&
      cabeza_asiento_original&.estado == true && cabeza_asiento_original&.is_validated == true
    valido_reverso = reversa&.estado == 'procesada' && reversa.evento_key == "#{original&.evento_key}_reversa" &&
      reversa.origen_type == 'NotaCreditoCompra' && reversa.origen_id.to_s == nota_credito_compra_id.to_s &&
      reversa.cabeza_asiento_contable_id.to_s == cabeza_asiento_reverso_id.to_s &&
      cabeza_asiento_reverso&.estado == true && cabeza_asiento_reverso&.is_validated == true
    errors.add(:contabilizacion_automatica_original, 'debe ser el posting procesado de esta NC de compra.') unless valido_original
    errors.add(:contabilizacion_automatica_reversa, 'debe ser el posting procesado de reversa de esta NC.') unless valido_reverso
    errors.add(:fecha_efectiva, 'debe coincidir con la fecha del asiento reverso.') unless
      cabeza_asiento_reverso&.fecha_equivalente&.to_date == fecha_efectiva&.to_date
    errors.add(:fecha_efectiva, 'no puede ser anterior a la fecha del posting original.') if
      cabeza_asiento_original&.fecha_equivalente && fecha_efectiva &&
      cabeza_asiento_original.fecha_equivalente.to_date > fecha_efectiva.to_date
  end

  def asiento_reverso_espeja_todo_el_posting
    return unless contabilizacion_automatica_original && contabilizacion_automatica_reversa

    originales = DetalleAsientoContable.where(cabeza_asiento_contable_id: cabeza_asiento_original_id).to_a
    reversos = DetalleAsientoContable.where(cabeza_asiento_contable_id: cabeza_asiento_reverso_id).to_a
    origenes_validos = (originales + reversos).all? do |linea|
      linea.origen_type == 'NotaCreditoCompra' && linea.origen_id.to_s == nota_credito_compra_id.to_s
    end
    espejo = origenes_validos && originales.any? && originales.length == reversos.length &&
      firmas(originales, invertir_lados: true).sort_by(&:to_json) == firmas(reversos).sort_by(&:to_json)
    errors.add(:cabeza_asiento_reverso, 'debe espejear todas las líneas GL originales, cuentas, dimensiones e identidades de origen.') unless espejo
  end

  def firmas(lineas, invertir_lados: false)
    lineas.map do |linea|
      debito = decimal(linea.valor_debito.presence || 0)
      credito = decimal(linea.valor_credito.presence || 0)
      [
        linea.cuenta_contable_auxiliar_id.to_s, linea.cuenta_contable_control_id.to_s,
        (invertir_lados ? credito : debito).to_s('F'), (invertir_lados ? debito : credito).to_s('F'),
        linea.rol_contable.to_s, linea.tercero_type.to_s, linea.tercero_id.to_s,
        linea.entidad_type.to_s, linea.entidad_id.to_s, linea.cuenta_comun,
        linea.forma_pago.to_s,
        linea.origen_type.to_s, linea.origen_id.to_s, linea.origen_detalle_type.to_s,
        linea.origen_detalle_id.to_s, snapshot_detalle_origen(linea)
      ]
    end
  end

  def snapshot_detalle_origen(linea)
    detalle = linea.origen_detalle
    return nil unless detalle.is_a?(DetalleNotaCreditoCompra)

    %w[
      id nota_credito_compra_id detalle_factura_id naturaleza codigo_origen_snapshot
      descripcion_origen_snapshot unidad_origen_snapshot cantidad_documento cantidad_base
      cantidad_origen_snapshot cantidad_base_origen_snapshot importe_base_origen_snapshot
      importe_descuento_origen_snapshot importe_itbis_origen_snapshot importe_total_origen_snapshot
      importe_total_funcional_origen_snapshot importe_itbis_funcional_origen_snapshot
      importe_descuento_funcional_origen_snapshot importe_base importe_descuento importe_itbis
      importe_otros importe_total tasa_factura_snapshot movimiento_inventario_valorizado_id
      movimiento_wac_devolucion_id
    ].index_with { |campo| detalle.public_send(campo) }
  end

  def decimal(value)
    BigDecimal(value.to_s).round(6, BigDecimal::ROUND_HALF_UP)
  end

  def rechazar_mutacion
    errors.add(:base, 'La reversa de una nota de crédito de compra es inmutable.')
    throw(:abort)
  end
end
