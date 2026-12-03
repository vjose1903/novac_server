class ConciliacionBancariaMatch < ApplicationRecord
  self.table_name = 'conciliaciones_bancarias_matches'
  belongs_to :partida_extracto_bancario
  belongs_to :detalle_asiento_contable
  belongs_to :usuario, class_name: 'User'
  belongs_to :usuario_desvinculador, class_name: 'User', optional: true

  validates :detalle_asiento_contable_id, uniqueness: { conditions: -> { where(desvinculado_at: nil) } }, if: :activo?
  validate :solo_cambio_a_desvinculacion
  before_update :proteger_match_cerrado
  before_destroy :impedir_borrado

  scope :activos, -> { where(desvinculado_at: nil) }

  def activo?
    desvinculado_at.nil?
  end

  private

  def solo_cambio_a_desvinculacion
    return if new_record?
    return if changes.keys.all? { |key| %w[desvinculado_at usuario_desvinculador_id updated_at].include?(key) }

    errors.add(:base, 'La relación de conciliación es inmutable.')
  end

  def proteger_match_cerrado
    return if partida_extracto_bancario&.conciliacion_bancaria&.estado == 'abierta'

    errors.add(:base, 'Los matches de una conciliación cerrada o cancelada son inmutables.')
    throw(:abort)
  end

  def impedir_borrado
    errors.add(:base, 'El historial de matches no se borra; desvincule la partida mientras la conciliación siga abierta.')
    throw(:abort)
  end
end
