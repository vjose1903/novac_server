class SaldoInventarioValorizado < ApplicationRecord
  belongs_to :articulo

  validates :cantidad_base, :valor_funcional, :costo_promedio_funcional, presence: true
  validates :cantidad_base, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :costo_promedio_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :articulo_id, uniqueness: true
end
