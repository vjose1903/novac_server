class NotaEstadoFinanciero < ApplicationRecord
  self.table_name = 'notas_estados_financieros'

  belongs_to :cuenta_contable, optional: true
  belongs_to :user

  validates :desde, :hasta, :anterior_desde, :anterior_hasta, :clave, :version, :titulo, :contenido,
    :referencia, :huella, :estados_snapshot, presence: true
  validates :clave, format: { with: /\A[a-zA-Z0-9_]{1,60}\z/ }
  validates :titulo, length: { maximum: 200 }
  validates :contenido, :referencia, length: { maximum: 10_000 }
  validates :version, numericality: { only_integer: true, greater_than: 0 }
  validates :huella, format: { with: /\A[0-9a-f]{64}\z/ }
  before_update :inmutable
  before_destroy :inmutable

  private

  def inmutable
    errors.add(:base, 'La nota es histórica; registre una nueva versión.')
    throw(:abort)
  end
end
