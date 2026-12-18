class ReversionRetencionAplicadaContable < ApplicationRecord
  self.table_name = 'reversiones_retenciones_aplicadas_contables'
  belongs_to :retencion_aplicada_contable
  belongs_to :usuario, class_name: 'User'
  validates :fecha_efectiva, :motivo, :evidencia, :request_key, :request_fingerprint, presence: true
  def readonly?; persisted? || super; end
end
