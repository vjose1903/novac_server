class ReversionAjusteCobroContable < ApplicationRecord
  self.table_name = 'reversiones_ajustes_cobros_contables'
  belongs_to :ajuste_cobro_contable
  belongs_to :usuario, class_name: 'User'
  validates :fecha_efectiva, :motivo, :evidencia, :request_key, :request_fingerprint, presence: true
  def readonly?; persisted? || super; end
end
