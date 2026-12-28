class PartidaExtractoBancario < ApplicationRecord
  self.table_name = 'partidas_extractos_bancarios'
  belongs_to :conciliacion_bancaria
  belongs_to :usuario_creador, class_name: 'User'
  has_many :conciliaciones_bancarias_matches, class_name: 'ConciliacionBancariaMatch', dependent: :restrict_with_error

  has_one :identificacion_cargo_bancario, dependent: :restrict_with_error

  validates :fecha, :referencia, :descripcion, :monto, presence: true
  validates :referencia, uniqueness: { scope: :conciliacion_bancaria_id, case_sensitive: false }
  validates :monto, numericality: { other_than: 0 }
  validate :conciliacion_abierta
  before_update :no_permitir_edicion
  before_destroy :no_permitir_borrado

  private

  def conciliacion_abierta
    errors.add(:base, 'Solo se pueden agregar partidas a una conciliación abierta.') unless conciliacion_bancaria&.estado == 'abierta'
  end

  def no_permitir_edicion
    errors.add(:base, 'Las partidas del extracto son inmutables; elimine y vuelva a registrar antes del cierre.')
    throw(:abort)
  end

  def no_permitir_borrado
    if ImportacionExtractoBancario.where("partida_ids @> ?::jsonb", [id].to_json).exists?
      errors.add(:base, 'La partida pertenece a un lote importado y conserva evidencia histórica.')
      throw(:abort)
    end
    unless conciliacion_bancaria&.estado == 'abierta'
      errors.add(:base, 'Las partidas de una conciliación cerrada o cancelada son inmutables.')
      throw(:abort)
    end
  end
end
