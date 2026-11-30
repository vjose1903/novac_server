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
    dependent: :restrict_with_error

  validates :version, numericality: { only_integer: true, greater_than: 0 }, uniqueness: true
  validates :vigente_desde, :motivo, :publicada_at, presence: true
  validates :vigente_desde, uniqueness: true
  validates :motivo, length: { maximum: 500 }
  validate :requiere_cuentas

  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def requiere_cuentas
    return if cuentas_efectivo_configuradas.target.any? || cuentas_efectivo_configuradas.exists?

    errors.add(:cuentas_efectivo_configuradas, 'debe incluir al menos una cuenta publicada.')
  end

  def rechazar_mutacion
    errors.add(:base, 'Las versiones publicadas son inmutables; publique una nueva versión con fecha posterior.')
    throw(:abort)
  end
end
