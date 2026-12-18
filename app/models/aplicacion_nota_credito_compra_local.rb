class AplicacionNotaCreditoCompraLocal < ApplicationRecord
  self.table_name = 'aplicaciones_notas_credito_compra_locales'
  belongs_to :nota_credito_compra
  belongs_to :cabecera_factura
  belongs_to :detalle_asiento_cxp, class_name: 'DetalleAsientoContable'
  belongs_to :contabilizacion_automatica
  belongs_to :usuario, class_name: 'User'
  validates :fecha_efectiva, presence: true
  validates :monto, numericality: { greater_than: 0 }
  def readonly?; persisted? || super; end
end
