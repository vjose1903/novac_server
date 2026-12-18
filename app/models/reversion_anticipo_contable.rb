class ReversionAnticipoContable < ApplicationRecord
  self.table_name = 'reversiones_anticipos_contables'
  belongs_to :anticipo_contable
  belongs_to :aplicacion_anticipo_contable, optional: true
  belongs_to :devolucion_anticipo_contable, optional: true
  belongs_to :usuario, class_name: 'User'
  validates :fecha_efectiva, :motivo, :evidencia, :request_key, :request_fingerprint, presence: true
  def readonly?; persisted? || super; end
end
