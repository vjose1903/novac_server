class AsignacionRecepcionCompra < ApplicationRecord
  self.table_name = 'asignaciones_recepciones_compras'

  belongs_to :recepcion_compra_detalle
  belongs_to :detalle_factura
  belongs_to :detalle_asiento_recepcion, class_name: 'DetalleAsientoContable'
  belongs_to :cuenta_contable_recepcion, class_name: 'CuentaContable'

  validates :valor_funcional, numericality: { greater_than: 0 }
  validates :detalle_factura_id, uniqueness: true
  before_update :inmutable
  before_destroy :inmutable

  private

  def inmutable
    errors.add(:base, 'La asignación de recepción es histórica.')
    throw(:abort)
  end
end
