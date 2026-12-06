class ConfiguracionMonedaExtranjera < ApplicationRecord
  self.table_name = 'configuraciones_monedas_extranjeras'
  EVENTOS_REQUERIDOS_PUBLICACION = %w[factura_venta recibo_ingreso].freeze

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
  has_many :politicas_monedas_extranjeras,
    -> { order(:evento_key) },
    class_name: 'PoliticaMonedaExtranjera',
    dependent: :restrict_with_error,
    inverse_of: :configuracion_moneda_extranjera

  validates :version, numericality: { only_integer: true, greater_than: 0 }, uniqueness: true
  validates :vigente_desde, uniqueness: true
  validates :vigente_desde, :motivo, :publicada_at, presence: true
  validates :motivo, length: { maximum: 500 }
  validate :politicas_completas_para_publicacion

  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def politicas_completas_para_publicacion
    return unless publicada_at.present? && (publicacion_en_progreso? || new_record?)

    eventos = politicas_monedas_extranjeras.map(&:evento_key)
    requeridos = EVENTOS_REQUERIDOS_PUBLICACION
    faltantes = requeridos - eventos
    errors.add(:politicas_monedas_extranjeras, "faltan políticas publicables: #{faltantes.join(', ')}.") if faltantes.any?
    permitidos = PoliticaMonedaExtranjera::EVENTOS
    extra = eventos - permitidos
    errors.add(:politicas_monedas_extranjeras, "contiene eventos no permitidos: #{extra.join(', ')}.") if extra.any?
    errors.add(:politicas_monedas_extranjeras, 'no puede repetir eventos.') unless eventos.uniq.length == eventos.length
  end

  def rechazar_mutacion
    errors.add(:base, 'Las versiones de configuración son inmutables; cree una nueva versión para cambiar la política.')
    throw(:abort)
  end
end
