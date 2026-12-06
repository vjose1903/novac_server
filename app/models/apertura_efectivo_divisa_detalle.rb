class AperturaEfectivoDivisaDetalle < ApplicationRecord
  belongs_to :apertura_efectivo_divisa, inverse_of: :detalles
  belongs_to :detalle_asiento_contable
  belongs_to :cuenta_contable
  belongs_to :divisa

  validates :divisa_codigo_snapshot, :fecha_tasa, :fuente_tasa, presence: true
  validates :unidades, :tasa_aplicada, :importe_funcional, numericality: { greater_than: 0 }
  validates :detalle_asiento_contable_id, uniqueness: { conditions: -> { where(liberada_at: nil) } }, if: -> { liberada_at.nil? }
  validates :cuenta_contable_id, uniqueness: { scope: %i[apertura_efectivo_divisa_id divisa_id] }
  validate :solo_borrador
  validate :snapshot_coincide_con_gl
  validate :divisa_no_funcional
  validate :escala_y_conversion
  before_update :bloquear_actualizacion_fuera_de_borrador
  before_destroy :bloquear_eliminacion_aprobada

  private

  def solo_borrador
    return if apertura_efectivo_divisa&.estado == 'borrador'

    errors.add(:base, 'Las posiciones aprobadas son inmutables.')
  end

  def snapshot_coincide_con_gl
    detalle = detalle_asiento_contable
    return unless detalle

    unless cuenta_contable_id.to_s == detalle.cuenta_contable_auxiliar_id.to_s && detalle.cuenta_contable_auxiliar&.is_control == false
      errors.add(:cuenta_contable, 'debe coincidir con la cuenta auxiliar de la línea GL seleccionada.')
    end
    importe_gl = detalle.valor_debito.to_d - detalle.valor_credito.to_d
    errors.add(:importe_funcional, 'debe coincidir con el débito neto de la línea GL.') unless importe_gl.round(6, BigDecimal::ROUND_HALF_UP) == importe_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP)
  end

  def divisa_no_funcional
    return unless divisa&.is_principal?

    errors.add(:divisa, 'la posición inicial debe usar una moneda extranjera.')
  end

  def escala_y_conversion
    return if unidades.blank? || tasa_aplicada.blank? || importe_funcional.blank?

    esperado = (unidades.to_d * tasa_aplicada.to_d).round(6, BigDecimal::ROUND_HALF_UP)
    errors.add(:importe_funcional, 'no coincide con unidades por tasa aplicada.') unless esperado == importe_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP)
  end

  def bloquear_actualizacion_fuera_de_borrador
    return if apertura_efectivo_divisa&.estado == 'borrador'

    errors.add(:base, 'Las posiciones aprobadas son inmutables.')
    throw(:abort)
  end

  def bloquear_eliminacion_aprobada
    return if apertura_efectivo_divisa&.estado == 'borrador'

    errors.add(:base, 'Las posiciones aprobadas no se pueden eliminar.')
    throw(:abort)
  end
end
