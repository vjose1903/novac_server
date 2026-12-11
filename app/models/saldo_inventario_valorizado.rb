class SaldoInventarioValorizado < ApplicationRecord
  self.table_name = 'saldos_inventario_valorizados'
  self.primary_key = 'articulo_id'

  belongs_to :articulo

  validates :cantidad_base, :valor_funcional, :costo_promedio_funcional, presence: true
  validates :cantidad_base, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :costo_promedio_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :articulo_id, uniqueness: true
  validate :cantidad_y_valor_coherentes

  private

  def cantidad_y_valor_coherentes
    cantidad = cantidad_base.to_d
    valor = valor_funcional.to_d
    promedio = costo_promedio_funcional.to_d

    if cantidad.zero?
      errors.add(:valor_funcional, 'debe ser cero cuando no hay cantidad en inventario.') unless valor.zero?
      errors.add(:costo_promedio_funcional, 'debe ser cero cuando no hay cantidad en inventario.') unless promedio.zero?
      return
    end

    errors.add(:valor_funcional, 'debe ser mayor que cero cuando hay cantidad en inventario.') unless valor.positive?
    errors.add(:costo_promedio_funcional, 'debe ser mayor que cero cuando hay cantidad en inventario.') unless promedio.positive?
  end
end
