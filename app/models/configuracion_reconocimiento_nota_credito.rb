class ConfiguracionReconocimientoNotaCredito < ApplicationRecord
  self.table_name = 'configuraciones_reconocimiento_notas_credito'
  include HistorialFiscalInmutable

  belongs_to :actor, class_name: 'User'
  validates :version, :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :reconocimiento, inclusion: { in: %w[al_aceptar_dgii] }
  validates :fecha_contable, inclusion: { in: %w[fecha_documento] }
  validates :inventario, inclusion: { in: %w[al_aceptar_dgii] }

  def self.vigente(fecha)
    where('vigente_desde <= ?', fecha).order(vigente_desde: :desc).first
  end
end
