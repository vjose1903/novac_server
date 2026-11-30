class ReversionLiquidacionTransferencia < ApplicationRecord
  self.table_name = 'reversiones_liquidaciones_transferencias'

  belongs_to :liquidacion_transferencia
  belongs_to :user
  belongs_to :contabilizacion_automatica
  belongs_to :cabeza_asiento_contable

  validates :request_key, :request_fingerprint, :motivo, :evidencia_reverso_bancario, :fecha_efectiva, presence: true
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
