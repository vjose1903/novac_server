class RecepcionCompraDetalle < ApplicationRecord
  self.table_name = 'recepciones_compras_detalles'

  belongs_to :recepcion_compra, inverse_of: :detalles
  belongs_to :articulo
  has_many :asignaciones, class_name: 'AsignacionRecepcionCompra', dependent: :restrict_with_error

  validates :cantidad_base, :costo_unitario_funcional, :valor_funcional, numericality: { greater_than: 0 }
  before_update :inmutable
  before_destroy :inmutable

  private

  def inmutable
    errors.add(:base, 'El detalle de recepción es histórico.')
    throw(:abort)
  end
end
