class DetalleProduccionIngrediente < ApplicationRecord
  self.table_name = 'detalles_produccion_ingredientes'

  belongs_to :detalle_produccion
  belongs_to :articulo

  validates :cantidad_en_unidades, presence: true, numericality: { greater_than: 0 }
  validates :medida, presence: true
end
