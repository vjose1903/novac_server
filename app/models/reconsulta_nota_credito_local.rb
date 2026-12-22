class ReconsultaNotaCreditoLocal < ApplicationRecord
  self.table_name = 'reconsultas_notas_credito_locales'
  include HistorialFiscalInmutable

  belongs_to :reserva_nota_credito_electronica_local
  belongs_to :actor, class_name: 'User'
  validates :clave, :motivo, :estado_fiscal_previo, :encf, presence: true
  validates :clave, length: { maximum: 128 }, uniqueness: true
  validates :motivo, length: { maximum: 1000 }
end
