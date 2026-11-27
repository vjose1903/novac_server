class HistoricoProduccionIngrediente < ApplicationRecord
  self.table_name = 'historico_produccion_ingredientes'

  belongs_to :historico_produccion
  belongs_to :articulo

  validates :cantidad_en_unidades, presence: true, numericality: { greater_than: 0 }
  validates :medida, presence: true
end
