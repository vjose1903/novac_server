class DetalleNotaCreditoCompra < ApplicationRecord
  self.table_name = 'detalles_notas_credito_compras'
  NATURALEZAS = %w[devolucion_fisica ajuste_no_fisico].freeze

  belongs_to :nota_credito_compra, inverse_of: :detalles
  belongs_to :detalle_factura
  belongs_to :movimiento_inventario_valorizado, optional: true

  validates :naturaleza, inclusion: { in: NATURALEZAS }
  validates :descripcion_origen_snapshot, :unidad_origen_snapshot, :divisa_codigo_snapshot, presence: true
  validates :cantidad_origen_snapshot, :cantidad_base_origen_snapshot,
    :importe_base_origen_snapshot, :importe_descuento_origen_snapshot,
    :importe_itbis_origen_snapshot, :importe_total_origen_snapshot,
    :importe_total_funcional_origen_snapshot, :importe_itbis_funcional_origen_snapshot,
    :importe_descuento_funcional_origen_snapshot,
    :importe_base, :importe_descuento, :importe_itbis, :importe_otros,
    :importe_total, :tasa_factura_snapshot, numericality: { greater_than_or_equal_to: 0 }
  validates :importe_base_origen_snapshot, :importe_total_origen_snapshot, :importe_total_funcional_origen_snapshot,
    :cantidad_origen_snapshot, :cantidad_base_origen_snapshot, :tasa_factura_snapshot,
    numericality: { greater_than: 0 }
  validates :cantidad_documento, :cantidad_base, numericality: { greater_than: 0 }, allow_nil: true
  validates :importe_base, :importe_total, numericality: { greater_than: 0 }
  validate :validar_naturaleza_y_cantidad
  validate :validar_importe_total
  validate :validar_linea_de_factura_de_la_nota
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def validar_naturaleza_y_cantidad
    if naturaleza == 'devolucion_fisica'
      errors.add(:cantidad_documento, 'es obligatoria para una devolución física.') unless cantidad_documento.present?
      errors.add(:cantidad_base, 'es obligatoria para una devolución física.') unless cantidad_base.present?
    elsif naturaleza == 'ajuste_no_fisico' && (cantidad_documento.present? || cantidad_base.present?)
      errors.add(:cantidad_documento, 'solo se permite para una devolución física.')
    end
  end

  def validar_importe_total
    return if [importe_base, importe_descuento, importe_itbis, importe_otros, importe_total].any?(&:nil?)

    esperado = importe_base.to_d - importe_descuento.to_d + importe_itbis.to_d + importe_otros.to_d
    errors.add(:importe_total, 'no coincide con base menos descuento más ITBIS y otros.') unless esperado == importe_total.to_d
  end

  def validar_linea_de_factura_de_la_nota
    return unless nota_credito_compra && detalle_factura
    return if detalle_factura.cabecera_factura_id == nota_credito_compra.cabecera_factura_id

    errors.add(:detalle_factura, 'debe pertenecer a la factura asociada a la nota.')
  end

  def rechazar_mutacion
    errors.add(:base, 'El detalle de la nota recibida es inmutable.')
    throw(:abort)
  end
end
