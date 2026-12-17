class ConfiguracionRevaluacionAuxiliarFx < ApplicationRecord
  self.table_name = 'configuraciones_revaluacion_auxiliares_fx'
  include HistorialFiscalInmutable

  FUENTES = %w[tasa_cambio_por_fecha captura_manual].freeze
  REVERSAS = %w[sin_reversa primer_dia_siguiente].freeze
  belongs_to :cuenta_ganancia, class_name: 'CuentaContable'
  belongs_to :cuenta_perdida, class_name: 'CuentaContable'
  belongs_to :actor, class_name: 'User'
  validates :version, numericality: { only_integer: true, greater_than: 0 }, uniqueness: true
  validates :vigente_desde, presence: true, uniqueness: true
  validates :fuente_tasa, inclusion: { in: FUENTES }
  validates :politica_reversa, inclusion: { in: REVERSAS }
  validate :cuentas_posteables

  def self.vigente(fecha)
    where('vigente_desde <= ?', fecha).order(vigente_desde: :desc).first
  end

  private

  def cuentas_posteables
    if cuenta_ganancia_id == cuenta_perdida_id
      errors.add(:base, 'Las cuentas de ganancia y pérdida deben ser distintas.')
    end
    [cuenta_ganancia, cuenta_perdida].compact.each do |cuenta|
      unless cuenta.estado? && !cuenta.is_control && cuenta.tipo == TipoGrupo.nominal
        errors.add(:base, 'Las cuentas deben ser nominales, auxiliares y activas.')
      end
    end
  end
end
