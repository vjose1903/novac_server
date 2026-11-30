class ReversionLiquidacionDeposito < ApplicationRecord
  self.table_name = 'reversiones_liquidaciones_depositos'

  belongs_to :liquidacion_deposito
  belongs_to :user
  belongs_to :contabilizacion_automatica
  belongs_to :cabeza_asiento_contable

  validates :fecha_efectiva, :motivo, :evidencia_reverso_bancario, :request_key, :request_fingerprint, presence: true
  validates :request_key, uniqueness: true
  validates :motivo, :evidencia_reverso_bancario, length: { maximum: 500 }
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def rechazar_mutacion
    errors.add(:base, 'La evidencia de reversa es append-only y no se puede modificar ni eliminar.')
    throw(:abort)
  end
end
