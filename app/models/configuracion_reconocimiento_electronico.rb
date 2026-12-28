class ConfiguracionReconocimientoElectronico < ApplicationRecord
  self.table_name = 'configuraciones_reconocimiento_electronico'
  include HistorialFiscalInmutable

  belongs_to :actor, class_name: 'User'
  validates :version, :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :reconocimiento, inclusion: { in: %w[al_aceptar_dgii] }
  validates :fecha_contable, inclusion: { in: %w[fecha_documento] }
  validates :inventario, inclusion: { in: %w[al_aceptar_dgii] }
  validates :alcance, inclusion: { in: %w[credito contado contado_mixto_local contado_tarjeta_local contado_efectivo_tarjeta_local fx conduces conduces_diferidos] }
  validates :pago, inclusion: { in: %w[al_aceptar_dgii] }, if: -> { alcance.in?(%w[contado contado_mixto_local contado_tarjeta_local contado_efectivo_tarjeta_local]) }

  def self.vigente(fecha, alcance: 'credito')
    where(alcance: alcance).where('vigente_desde <= ?', fecha).order(vigente_desde: :desc).first
  end
end
