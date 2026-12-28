class ConfiguracionConversionInformativa < ApplicationRecord
  self.table_name = 'configuraciones_conversiones_informativas'
  include HistorialFiscalInmutable
  belongs_to :actor, class_name: 'User'
  validates :version, :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :tratamiento, inclusion: { in: %w[conservar_origen_sin_efectos] }

  def self.vigente(fecha)
    where('vigente_desde <= ?', fecha).order(vigente_desde: :desc).first
  end
end
