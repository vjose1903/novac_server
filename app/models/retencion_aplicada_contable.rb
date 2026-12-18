class RetencionAplicadaContable < ApplicationRecord
  self.table_name = 'retenciones_aplicadas_contables'
  belongs_to :evidencia_fiscal
  belongs_to :cabecera_factura
  belongs_to :detalle_asiento_factura, class_name: 'DetalleAsientoContable'
  belongs_to :cuenta_contable_documento, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_retencion, class_name: 'CuentaContable'
  belongs_to :tercero, polymorphic: true
  belongs_to :usuario, class_name: 'User'
  has_one :reversion, class_name: 'ReversionRetencionAplicadaContable', foreign_key: :retencion_aplicada_contable_id
  scope :activas, -> { where.not(id: ReversionRetencionAplicadaContable.select(:retencion_aplicada_contable_id)) }

  def self.bloquear_documento!(id)
    CabeceraFactura.lock.find(id)
    raise ArgumentError, 'La factura tiene retenciones aplicadas; reviértalas primero.' if activas.exists?(cabecera_factura_id: id)
  end
  validates :tipo_tercero, inclusion: { in: %w[cliente suplidor] }
  validates :tipo, inclusion: { in: %w[itbis isr] }
  validates :monto, numericality: { greater_than: 0 }
  validates :fecha_efectiva, :evidencia, :request_key, :request_fingerprint, presence: true
  def readonly?; persisted? || super; end
end
