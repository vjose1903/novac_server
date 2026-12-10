class NotaCreditoCompraReservaDocumento < ApplicationRecord
  self.table_name = 'nota_credito_compra_reservas_documentos'

  belongs_to :nota_credito_compra
  belongs_to :suplidor

  validates :numero_documento, :numero_documento_normalizado, presence: true, length: { maximum: 100 }
  validates :nota_credito_compra_id, uniqueness: true
end
