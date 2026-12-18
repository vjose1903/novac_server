class DevolucionAnticipoContable < ApplicationRecord
  self.table_name = 'devoluciones_anticipos_contables'
  belongs_to :anticipo_contable
  belongs_to :usuario, class_name: 'User'
  validates :monto, numericality: { greater_than: 0 }
  validates :fecha_efectiva, :evidencia, :request_key, :request_fingerprint, presence: true
  def readonly?; persisted? || super; end
end
