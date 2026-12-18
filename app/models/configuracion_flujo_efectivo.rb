class ConfiguracionFlujoEfectivo < ApplicationRecord
  self.table_name = 'configuraciones_flujos_efectivos'

  def iniciar_publicacion!
    @publicacion_en_progreso = true
  end

  def finalizar_publicacion!
    @publicacion_en_progreso = false
  end

  def publicacion_en_progreso?
    @publicacion_en_progreso == true
  end

  belongs_to :user_creacion, class_name: 'User'
  has_many :cuentas_efectivo_configuradas, -> { order(:cuenta_contable_id) },
    class_name: 'CuentaEfectivoConfigurada', inverse_of: :configuracion_flujo_efectivo,
    dependent: :restrict_with_error
  has_many :politicas_flujo_efectivo, -> { order(:politica) }, class_name: 'PoliticaFlujoEfectivo', inverse_of: :configuracion_flujo_efectivo, dependent: :restrict_with_error
  has_many :reglas_flujo_efectivo, -> { order(:orden) }, class_name: 'ReglaFlujoEfectivo', inverse_of: :configuracion_flujo_efectivo, dependent: :restrict_with_error

  validates :version, numericality: { only_integer: true, greater_than: 0 }, uniqueness: true
  validates :vigente_desde, :motivo, :publicada_at, presence: true
  validates :vigente_desde, uniqueness: true
  validates :motivo, length: { maximum: 500 }

  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def rechazar_mutacion
    errors.add(:base, 'Las versiones publicadas son inmutables; publique una nueva versión con fecha posterior.')
    throw(:abort)
  end
end
