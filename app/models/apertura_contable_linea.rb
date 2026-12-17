class AperturaContableLinea < ApplicationRecord
  self.table_name = 'apertura_contable_lineas'

  belongs_to :apertura_contable
  belongs_to :detalle_asiento_contable
  has_many :apertura_auxiliar_documentos, dependent: :restrict_with_error
  validates :snapshot, presence: true
  validates :detalle_asiento_contable_id, uniqueness: { scope: :apertura_contable_id }
  before_create :solo_borrador
  before_update :proteger_linea
  before_destroy :proteger_linea

  private

  def solo_borrador
    return if AperturaContable.where(id: apertura_contable_id).lock.pick(:estado) == 'borrador'

    proteger_linea
  end

  def proteger_linea
    errors.add(:base, 'Las líneas capturadas de apertura son inmutables.')
    throw(:abort)
  end
end
