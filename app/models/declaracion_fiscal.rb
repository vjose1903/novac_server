class DeclaracionFiscal < ApplicationRecord
  self.table_name = 'declaraciones_fiscales'
  include HistorialFiscalInmutable

  belongs_to :periodo_fiscal
  belongs_to :configuracion_fiscal
  belongs_to :actor, class_name: 'User'
  validates :mes, inclusion: { in: 1..12 }
  validates :version, :huella, presence: true
end
