class ConfiguracionChequesRecibidos < ApplicationRecord
  self.table_name = 'configuraciones_cheques_recibidos'
  belongs_to :cuenta_transitoria, class_name: 'CuentaContable'
  belongs_to :user
  validates :version, :vigente_desde, uniqueness: true, presence: true
  validates :motivo, presence: true, length: { maximum: 500 }
  validates :tratamiento_rechazo, inclusion: { in: ['revertir_cobro'] }, allow_nil: true
  before_update :inmutable
  before_destroy :inmutable

  def self.habilitada?
    ENV['NOVAC_CHEQUES_RECIBIDOS_HABILITADOS'] == 'true' ||
      (Rails.env.test? && ENV['NOVAC_TEST_CHEQUES_RECIBIDOS'] == '1')
  end

  private

  def inmutable
    errors.add(:base, 'La configuración publicada es inmutable.')
    throw(:abort)
  end
end
