class ConfiguracionReconocimientoNotaCredito < ApplicationRecord
  self.table_name = 'configuraciones_reconocimiento_notas_credito'
  include HistorialFiscalInmutable

  belongs_to :actor, class_name: 'User'
  validates :version, :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 1000 }
  validates :reconocimiento, inclusion: { in: %w[al_aceptar_dgii] }
  validates :fecha_contable, inclusion: { in: %w[fecha_documento] }
  validates :alcance, inclusion: { in: %w[credito debito debito_fx] }
  validates :inventario, inclusion: { in: %w[al_aceptar_dgii] }, if: -> { alcance == 'credito' }
  validates :inventario, inclusion: { in: %w[sin_movimiento] }, if: -> { %w[debito debito_fx].include?(alcance) }
  validates :tasa, inclusion: { in: %w[historica_factura] }, if: -> { alcance == 'debito_fx' }
  validates :representacion_fiscal, inclusion: { in: %w[una_unidad_ajuste] }, if: -> { alcance == 'debito_fx' }
  validates :evidencia_autorizacion_fiscal, presence: true, length: { maximum: 1000 }, if: -> { alcance == 'debito_fx' }

  def self.vigente(fecha, alcance: 'credito')
    where(alcance: alcance).where('vigente_desde <= ?', fecha).order(vigente_desde: :desc).first
  end
end
