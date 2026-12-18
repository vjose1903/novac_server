class AjusteCobroContable < ApplicationRecord
  self.table_name = 'ajustes_cobros_contables'
  belongs_to :cabecera_factura
  belongs_to :cliente
  belongs_to :divisa
  belongs_to :detalle_asiento_factura, class_name: 'DetalleAsientoContable'
  belongs_to :cuenta_contable_documento, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_descuento, class_name: 'CuentaContable'
  belongs_to :usuario, class_name: 'User'
  has_one :reversion, class_name: 'ReversionAjusteCobroContable', foreign_key: :ajuste_cobro_contable_id
  scope :activas, -> { where.not(id: ReversionAjusteCobroContable.select(:ajuste_cobro_contable_id)) }
  validates :monto, numericality: { greater_than: 0 }
  validates :fecha_efectiva, :evidencia, :motivo, :request_key, :request_fingerprint, presence: true
  def readonly?; persisted? || super; end
end
