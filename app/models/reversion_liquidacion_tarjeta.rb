class ReversionLiquidacionTarjeta < ApplicationRecord
  self.table_name = 'reversiones_liquidaciones_tarjetas'
  belongs_to :liquidacion_tarjeta
  belongs_to :usuario, class_name: 'User'
  validates :fecha_efectiva, :motivo, :evidencia, :request_key, :request_fingerprint, presence: true

  def readonly?
    persisted? || super
  end
end
