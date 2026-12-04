class EvidenciaMonedaDetalleAsiento < ApplicationRecord
  self.table_name = 'evidencias_moneda_detalles_asientos'

  FUENTES_TASA = %w[snapshot_operativo tasa_documento manual reversa apertura].freeze

  belongs_to :detalle_asiento_contable
  belongs_to :linea_plantilla_asiento_automatico, class_name: 'LineaPlantillaAsientoAutomatico'
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true

  validates :divisa_codigo_snapshot, :fecha_tasa, presence: true
  validates :es_moneda_funcional_snapshot, inclusion: { in: [true, false] }
  validates :importe_divisa, :tasa_aplicada, numericality: { greater_than: 0 }
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :detalle_asiento_contable_id, uniqueness: true
  validate :importe_funcional_coincide_con_detalle
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def importe_funcional_coincide_con_detalle
    detalle = detalle_asiento_contable
    return unless detalle && importe_divisa.present? && tasa_aplicada.present?

    importe_gl = detalle.valor_debito.presence || detalle.valor_credito
    return if importe_gl.blank?

    convertido = (importe_divisa.to_d * tasa_aplicada.to_d).round(6, BigDecimal::ROUND_HALF_UP)
    unless convertido == importe_gl.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      errors.add(:base, 'El importe y la tasa en divisa no coinciden con el importe funcional del detalle GL.')
    end
  end

  def rechazar_mutacion
    errors.add(:base, 'La evidencia monetaria es append-only y no se puede modificar ni eliminar.')
    throw(:abort)
  end
end
