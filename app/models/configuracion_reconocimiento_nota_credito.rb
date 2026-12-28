class ConfiguracionReconocimientoNotaCredito < ApplicationRecord
  self.table_name = 'configuraciones_reconocimiento_notas_credito'
  include HistorialFiscalInmutable

  belongs_to :actor, class_name: 'User'
  validates :version, :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :reconocimiento, inclusion: { in: %w[al_aceptar_dgii] }
  validates :fecha_contable, inclusion: { in: %w[fecha_documento] }
  validates :alcance, inclusion: { in: %w[credito debito] }
  validates :inventario, inclusion: { in: %w[al_aceptar_dgii] }, if: -> { alcance == 'credito' }
  validates :inventario, inclusion: { in: %w[sin_movimiento] }, if: -> { alcance == 'debito' }

  def self.vigente(fecha, alcance: 'credito')
    where(alcance: alcance).where('vigente_desde <= ?', fecha).order(vigente_desde: :desc).first
  end
end
