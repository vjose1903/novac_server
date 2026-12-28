class TransitoBancario < ApplicationRecord
  self.table_name = 'transitos_bancarios'
  belongs_to :conciliacion_bancaria
  belongs_to :detalle_asiento_contable
  belongs_to :usuario, class_name: 'User'
  validates :tipo, inclusion: { in: %w[cheque_pendiente deposito_transito] }
  validates :motivo, :request_key, :fecha_snapshot, :codigo_snapshot, presence: true
  def readonly?
    persisted? || super
  end
end
