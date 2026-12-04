class ReglaFlujoEfectivo < ApplicationRecord
  self.table_name = 'reglas_flujo_efectivo'

  ACTIVIDADES = %w[operacion inversion financiamiento transferencia_interna].freeze
  AJUSTES_INDIRECTOS = %w[mantener_signo invertir_signo sin_ajuste].freeze

  belongs_to :configuracion_flujo_efectivo
  belongs_to :cuenta_contable, optional: true

  validates :selector_tipo, inclusion: { in: %w[evento cuenta_contable manual] }
  validates :actividad, inclusion: { in: ACTIVIDADES }
  validates :rubro, presence: true, length: { maximum: 100 }
  validates :orden, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :configuracion_flujo_efectivo_id }
  validates :rubro, uniqueness: { scope: %i[configuracion_flujo_efectivo_id actividad], case_sensitive: false }, if: -> { selector_tipo == 'manual' }
  validates :ajuste_indirecto, inclusion: { in: AJUSTES_INDIRECTOS }, allow_nil: true
  validate :politica_clasificable
  validate :selector_exacto
  validate :selector_evento_publicado
  validate :metodo_compatible
  validate :cuenta_auxiliar_activa
  validate :solo_admitir_durante_publicacion
  before_update :inmutable
  before_destroy :inmutable

  def actividad_efectiva
    return actividad if politica_key.blank?

    politica_clasificacion&.opcion
  end

  def politica_clasificacion
    return if politica_key.blank?

    configuracion_flujo_efectivo&.politicas_flujo_efectivo&.detect { |politica| politica.politica == politica_key }
  end

  private

  def politica_clasificable
    return if politica_key.blank?
    unless %w[evento manual].include?(selector_tipo) && PoliticaFlujoEfectivo::CLASIFICABLES.include?(politica_key)
      errors.add(:politica_key, 'solo aplica a reglas de evento/manuales y políticas de intereses o dividendos.')
      return
    end
    politica = politica_clasificacion
    unless politica && %w[operacion inversion financiamiento].include?(politica.opcion)
      errors.add(:politica_key, 'debe referir a una política de intereses/dividendos del mismo snapshot con opción calculable.')
      return
    end
  end

  def selector_exacto
    if selector_tipo == 'evento'
      errors.add(:cuenta_contable, 'no aplica a un selector de evento.') if cuenta_contable_id.present?
      %i[fuente evento rol plantilla_key].each { |campo| errors.add(campo, 'es obligatorio y debe ser un token exacto.') if public_send(campo).blank? }
      errors.add(:plantilla_version, 'debe ser un entero positivo.') unless plantilla_version.to_i.positive?
      errors.add(:ajuste_indirecto, 'solo aplica a reglas operativas por cuenta del método indirecto.') if ajuste_indirecto.present?
    elsif selector_tipo == 'cuenta_contable'
      errors.add(:cuenta_contable, 'es obligatoria para el selector por auxiliar.') if cuenta_contable_id.blank?
      errors.add(:actividad, 'los ajustes por cuenta solo pueden pertenecer a operación.') unless actividad == 'operacion'
      errors.add(:fuente, 'no aplica a selector por cuenta.') if fuente.present?
      errors.add(:evento, 'no aplica a selector por cuenta.') if evento.present?
      errors.add(:rol, 'no aplica a selector por cuenta.') if rol.present?
      errors.add(:plantilla_key, 'no aplica a selector por cuenta.') if plantilla_key.present?
      errors.add(:plantilla_version, 'no aplica a selector por cuenta.') if plantilla_version.present?
      errors.add(:ajuste_indirecto, 'es obligatorio para cada ajuste operativo indirecto.') if ajuste_indirecto.blank?
    elsif selector_tipo == 'manual'
      errors.add(:cuenta_contable, 'no aplica a un selector manual.') if cuenta_contable_id.present?
      %i[fuente evento rol plantilla_key plantilla_version ajuste_indirecto].each do |campo|
        errors.add(campo, 'no aplica a un selector manual.') if public_send(campo).present?
      end
      errors.add(:actividad, 'las reglas manuales no pueden ser transferencias internas.') if actividad == 'transferencia_interna'
    end
    if actividad == 'transferencia_interna' && selector_tipo != 'evento'
      errors.add(:selector_tipo, 'las transferencias internas requieren una identidad de evento exacta.')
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
    if config.metodo == 'directo' && !%w[evento manual].include?(selector_tipo)
      errors.add(:selector_tipo, 'el método directo requiere selectores de evento o manuales.')
    elsif config.metodo == 'indirecto'
      if actividad == 'operacion' && selector_tipo == 'cuenta_contable'
        errors.add(:ajuste_indirecto, 'el ajuste indirecto por cuenta requiere una regla de signo explícita.') if ajuste_indirecto.blank?
      elsif !%w[evento manual].include?(selector_tipo)
        errors.add(:selector_tipo, 'la clasificación de efectivo indirecta requiere reglas de evento; solo los ajustes operativos pueden usar cuenta auxiliar.')
      end
    end
    return unless selector_tipo == 'evento' && actividad == 'transferencia_interna'

    politica_transferencias = config.politicas_flujo_efectivo.find { |politica| politica.politica == 'transferencias_propias' }
    unless politica_transferencias&.opcion == 'excluir_del_flujo'
      errors.add(:actividad, 'requiere configurar transferencias_propias como excluir_del_flujo.')
    end
  end

  def cuenta_auxiliar_activa
    return unless selector_tipo == 'cuenta_contable' && cuenta_contable
    errors.add(:cuenta_contable, 'debe ser una cuenta auxiliar real o nominal activa.') unless cuenta_contable.estado? && !cuenta_contable.is_control && %w[R N].include?(cuenta_contable.tipo)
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
