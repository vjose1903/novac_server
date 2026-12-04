class ConfiguracionMonedaExtranjera < ApplicationRecord
  self.table_name = 'configuraciones_monedas_extranjeras'

  belongs_to :user_creacion, class_name: 'User'
  has_many :politicas_monedas_extranjeras,
    -> { order(:evento_key) },
    dependent: :restrict_with_error,
    inverse_of: :configuracion_moneda_extranjera

  validates :version, numericality: { only_integer: true, greater_than: 0 }, uniqueness: true
  validates :vigente_desde, uniqueness: true
  validates :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 500 }

  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def rechazar_mutacion
    errors.add(:base, 'Las versiones de configuración son inmutables; cree una nueva versión para cambiar la política.')
    throw(:abort)
  end
end
