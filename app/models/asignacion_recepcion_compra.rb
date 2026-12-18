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

  # La factura reclasifica la cuenta transitoria; el inventario se publicó al recibirlo.
  def linea_inventario_historica
    detalle = recepcion_compra_detalle
    return unless detalle && detalle.valor_funcional.to_d == valor_funcional.to_d

    posting = ContabilizacionAutomatica.find_by(evento_key: 'recepcion_compra', origen_type: 'RecepcionCompra',
      origen_id: detalle.recepcion_compra_id, revision: 1, estado: 'procesada')
    asiento = posting&.cabeza_asiento_contable
    return unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?

    lineas = asiento.detalles_asientos_contables.where(origen_detalle_type: 'RecepcionCompraDetalle',
      origen_detalle_id: detalle.id, rol_contable: 'inventario').to_a
    linea = lineas.first
    return unless lineas.one? && linea.valor_debito.to_d == valor_funcional.to_d && linea.valor_credito.to_d.zero?

    linea
  end

  private

  def inmutable
    errors.add(:base, 'La asignación de recepción es histórica.')
    throw(:abort)
  end
end
