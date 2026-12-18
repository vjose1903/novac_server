class AplicacionAnticipoContable < ApplicationRecord
  self.table_name = 'aplicaciones_anticipos_contables'
  belongs_to :anticipo_contable
  belongs_to :cabecera_factura
  belongs_to :detalle_asiento_factura, class_name: 'DetalleAsientoContable'
  belongs_to :cuenta_contable_documento, class_name: 'CuentaContable'
  belongs_to :usuario, class_name: 'User'
  validates :monto, numericality: { greater_than: 0 }
  validates :fecha_efectiva, :evidencia, :request_key, :request_fingerprint, presence: true
  def readonly?; persisted? || super; end
end
