class ConfiguracionReemplazoFiscal < ApplicationRecord
  self.table_name = 'configuraciones_reemplazos_fiscales'
  include HistorialFiscalInmutable
  belongs_to :actor, class_name: 'User'
  validates :version, :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :tratamiento, inclusion: { in: %w[solo_identidad_fiscal] }
end
