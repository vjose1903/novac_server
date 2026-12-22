class ReconsultaReconocimientoElectronico < ApplicationRecord
  self.table_name = 'reconsultas_reconocimiento_electronico'
  include HistorialFiscalInmutable

  belongs_to :reconocimiento_venta_electronica
  belongs_to :actor, class_name: 'User'
  validates :clave, :motivo, :estado_fiscal_previo, :encf, presence: true
  validates :clave, length: { maximum: 128 }, uniqueness: true
  validates :motivo, length: { maximum: 1000 }
end
