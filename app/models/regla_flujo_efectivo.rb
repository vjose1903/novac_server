class ReglaFlujoEfectivo < ApplicationRecord
  self.table_name = 'reglas_flujo_efectivo'

  ACTIVIDADES = %w[operacion inversion financiamiento].freeze
  AJUSTES_INDIRECTOS = %w[mantener_signo invertir_signo sin_ajuste].freeze

  belongs_to :configuracion_flujo_efectivo
  belongs_to :cuenta_contable, optional: true

  validates :selector_tipo, inclusion: { in: %w[evento cuenta_contable] }
  validates :actividad, inclusion: { in: ACTIVIDADES }
  validates :rubro, presence: true, length: { maximum: 100 }
  validates :orden, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :configuracion_flujo_efectivo_id }
  validates :ajuste_indirecto, inclusion: { in: AJUSTES_INDIRECTOS }, allow_nil: true
  validate :selector_exacto
  validate :selector_evento_publicado
  validate :metodo_compatible
  validate :cuenta_auxiliar_activa
  validate :solo_admitir_durante_publicacion
  before_update :inmutable
  before_destroy :inmutable

  private

  def selector_exacto
    if selector_tipo == 'evento'
      errors.add(:cuenta_contable, 'no aplica a un selector de evento.') if cuenta_contable_id.present?
      %i[fuente evento rol plantilla_key].each { |campo| errors.add(campo, 'es obligatorio y debe ser un token exacto.') if public_send(campo).blank? }
      errors.add(:plantilla_version, 'debe ser un entero positivo.') unless plantilla_version.to_i.positive?
      errors.add(:ajuste_indirecto, 'solo aplica a reglas operativas por cuenta del método indirecto.') if ajuste_indirecto.present?
    elsif selector_tipo == 'cuenta_contable'
      errors.add(:cuenta_contable, 'es obligatoria para el selector por auxiliar.') if cuenta_contable_id.blank?
      errors.add(:fuente, 'no aplica a selector por cuenta.') if fuente.present?
      errors.add(:evento, 'no aplica a selector por cuenta.') if evento.present?
      errors.add(:rol, 'no aplica a selector por cuenta.') if rol.present?
      errors.add(:plantilla_key, 'no aplica a selector por cuenta.') if plantilla_key.present?
      errors.add(:plantilla_version, 'no aplica a selector por cuenta.') if plantilla_version.present?
      errors.add(:ajuste_indirecto, 'es obligatorio para cada ajuste operativo indirecto.') if ajuste_indirecto.blank?
    end
  end

  def selector_evento_publicado
    return unless selector_tipo == 'evento' && fuente.present? && evento.present? && rol.present? && plantilla_key.present? && plantilla_version.to_i.positive?
    return if Contabilidad::ConfiguracionFlujoEfectivo.new.selector_evento_disponible?(
      fuente: fuente, evento: evento, rol: rol, plantilla_key: plantilla_key, plantilla_version: plantilla_version
    )

    errors.add(:base, 'La identidad fuente/evento/rol/plantilla/versión no existe en postings históricos; seleccione una opción exacta disponible.')
  end

  def metodo_compatible
    config = configuracion_flujo_efectivo
    return unless config&.metodo.present?
    if config.metodo == 'directo' && selector_tipo != 'evento'
      errors.add(:selector_tipo, 'el método directo requiere selectores de evento.')
    elsif config.metodo == 'indirecto'
      if actividad == 'operacion' && selector_tipo != 'cuenta_contable'
        errors.add(:selector_tipo, 'operación indirecta requiere una cuenta auxiliar exacta.')
      elsif actividad != 'operacion' && selector_tipo != 'evento'
        errors.add(:selector_tipo, 'inversión y financiamiento requieren reglas de evento bruto.')
      end
    end
  end

  def cuenta_auxiliar_activa
    return unless selector_tipo == 'cuenta_contable' && cuenta_contable
    errors.add(:cuenta_contable, 'debe ser una cuenta auxiliar real y activa.') unless cuenta_contable.estado? && !cuenta_contable.is_control && cuenta_contable.tipo == 'R'
  end

  def inmutable
    errors.add(:base, 'Las reglas de una versión publicada son inmutables.')
    throw(:abort)
  end

  def solo_admitir_durante_publicacion
    return unless new_record?
    return if configuracion_flujo_efectivo&.new_record? || configuracion_flujo_efectivo&.publicacion_en_progreso?

    errors.add(:configuracion_flujo_efectivo, 'ya está publicada; publique un snapshot nuevo para modificar reglas.')
  end
end
