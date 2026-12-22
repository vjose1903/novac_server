class AperturaImportacionContable < ApplicationRecord
  self.table_name = 'aperturas_importaciones_contables'
  include HistorialFiscalInmutable
  belongs_to :apertura_contable
  belongs_to :actor, class_name: 'User'
  validates :lote, :huella, :archivo, presence: true
end
