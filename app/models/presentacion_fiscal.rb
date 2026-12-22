class PresentacionFiscal < ApplicationRecord
  self.table_name = 'presentaciones_fiscales'
  include HistorialFiscalInmutable

  belongs_to :declaracion_fiscal
  belongs_to :actor, class_name: 'User'
  validates :formato, inclusion: { in: %w[606 607] }
  validates :fecha_presentacion, :referencia, :huella_declaracion, :huella_archivo, :huella_acuse, presence: true
end
