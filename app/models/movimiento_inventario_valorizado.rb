class MovimientoInventarioValorizado < ApplicationRecord
  self.table_name = 'movimientos_inventario_valorizados'

  belongs_to :articulo
  belongs_to :apertura_inventario_detalle, inverse_of: :movimiento_inventario_valorizado
  belongs_to :user

  validates :fecha_efectiva, :tipo, :cantidad_base, :costo_unitario_funcional,
    :valor_funcional, :request_key, presence: true
  validates :tipo, inclusion: { in: ['apertura'] }
  validates :cantidad_base, numericality: { greater_than_or_equal_to: 0 }
  validates :costo_unitario_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :request_key, uniqueness: true
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

  def bloquear_mutacion
    errors.add(:base, 'Los movimientos valorizados son inmutables; corríjalos con un movimiento compensatorio.')
    throw(:abort)
  end
end
