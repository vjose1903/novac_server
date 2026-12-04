class ReglaFlujoEfectivo < ApplicationRecord
  self.table_name = 'reglas_flujo_efectivo'

  ACTIVIDADES = %w[operacion inversion financiamiento transferencia_interna].freeze
  AJUSTES_INDIRECTOS = %w[mantener_signo invertir_signo sin_ajuste].freeze
  CLASES_AJUSTE = %w[capital_trabajo partida_no_monetaria reclasificacion_politica saldo_devengado_politica reclasificacion_no_operativa sin_ajuste].freeze
  ACTIVIDADES_DESTINO = %w[inversion financiamiento].freeze

  belongs_to :configuracion_flujo_efectivo
  belongs_to :cuenta_contable, optional: true

  validates :selector_tipo, inclusion: { in: %w[evento cuenta_contable manual] }
  validates :actividad, inclusion: { in: ACTIVIDADES }
  validates :rubro, presence: true, length: { maximum: 100 }
  validates :orden, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :configuracion_flujo_efectivo_id }
  validates :rubro, uniqueness: { scope: %i[configuracion_flujo_efectivo_id actividad], case_sensitive: false }, if: -> { selector_tipo == 'manual' }
  validates :ajuste_indirecto, inclusion: { in: AJUSTES_INDIRECTOS }, allow_nil: true
  validates :clase_ajuste, inclusion: { in: CLASES_AJUSTE }, allow_nil: true
  validate :politica_clasificable
  validate :selector_exacto
  validate :selector_evento_publicado
  validate :metodo_compatible
  validate :cuenta_auxiliar_activa
  validate :solo_admitir_durante_publicacion
  before_update :inmutable
  before_destroy :inmutable

  def actividad_efectiva
    return actividad if selector_tipo == 'cuenta_contable' || politica_key.blank?

    politica_clasificacion&.opcion
  end

  def politica_clasificacion
    return if politica_key.blank?

    configuracion_flujo_efectivo&.politicas_flujo_efectivo&.detect { |politica| politica.politica == politica_key }
  end

  private

  def politica_clasificable
    return if politica_key.blank?
    selector_admitido = %w[evento manual].include?(selector_tipo) ||
      (selector_tipo == 'cuenta_contable' && %w[reclasificacion_politica saldo_devengado_politica].include?(clase_ajuste))
    unless selector_admitido && PoliticaFlujoEfectivo::CLASIFICABLES.include?(politica_key)
      errors.add(:politica_key, 'no es compatible con este selector/clase o política.')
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
      if configuracion_flujo_efectivo&.metodo == 'indirecto'
        errors.add(:clase_ajuste, 'es obligatoria para cada cuenta del método indirecto.') if clase_ajuste.blank?
        if clase_ajuste == 'reclasificacion_politica'
          errors.add(:ajuste_indirecto, 'no aplica; el sistema revierte el impacto de resultado.') if ajuste_indirecto.present?
        elsif clase_ajuste == 'reclasificacion_no_operativa'
          errors.add(:ajuste_indirecto, 'no aplica; el sistema revierte el impacto de resultado.') if ajuste_indirecto.present?
        elsif %w[saldo_devengado_politica sin_ajuste].include?(clase_ajuste)
          errors.add(:ajuste_indirecto, 'debe ser sin_ajuste para esta clase.') unless ajuste_indirecto == 'sin_ajuste'
        else
          errors.add(:ajuste_indirecto, 'debe ser explícito para capital de trabajo o partidas no monetarias.') unless %w[mantener_signo invertir_signo].include?(ajuste_indirecto)
        end
        policy_required = %w[reclasificacion_politica saldo_devengado_politica].include?(clase_ajuste)
        errors.add(:politica_key, 'es obligatoria para esta clase.') if policy_required && politica_key.blank?
        errors.add(:politica_key, 'no aplica a esta clase.') if !policy_required && politica_key.present?
        dedicated_required = %w[partida_no_monetaria reclasificacion_politica saldo_devengado_politica reclasificacion_no_operativa].include?(clase_ajuste)
        errors.add(:cuenta_dedicada, 'debe confirmarse para cuentas de naturaleza/política específica.') if dedicated_required && cuenta_dedicada != true
        errors.add(:cuenta_dedicada, 'solo aplica a cuentas de naturaleza/política específica.') if !dedicated_required && !cuenta_dedicada.nil?
        if clase_ajuste == 'reclasificacion_no_operativa'
          errors.add(:cuenta_contable, 'debe ser una cuenta nominal N.') if cuenta_contable&.tipo != 'N'
          errors.add(:actividad_destino, 'debe ser inversion o financiamiento.') unless ACTIVIDADES_DESTINO.include?(actividad_destino)
        elsif actividad_destino.present?
          errors.add(:actividad_destino, 'solo aplica a reclasificación no operativa.')
        end
      else
        errors.add(:clase_ajuste, 'solo aplica a cuentas del método indirecto.') if clase_ajuste.present?
        errors.add(:politica_key, 'solo aplica a reglas de evento/manual en el método directo.') if politica_key.present?
        errors.add(:cuenta_dedicada, 'solo aplica a clases de ajuste indirecto dedicadas.') if !cuenta_dedicada.nil?
        errors.add(:actividad_destino, 'solo aplica a reclasificación no operativa del método indirecto.') if actividad_destino.present?
        errors.add(:ajuste_indirecto, 'es obligatorio para cada ajuste indirecto por cuenta.') if ajuste_indirecto.blank?
      end
    elsif selector_tipo == 'manual'
      errors.add(:cuenta_contable, 'no aplica a un selector manual.') if cuenta_contable_id.present?
      %i[fuente evento rol plantilla_key plantilla_version ajuste_indirecto clase_ajuste actividad_destino].each do |campo|
        errors.add(campo, 'no aplica a un selector manual.') if public_send(campo).present?
      end
      errors.add(:cuenta_dedicada, 'no aplica a un selector manual.') if !cuenta_dedicada.nil?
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
        case clase_ajuste
        when 'capital_trabajo', 'partida_no_monetaria'
          errors.add(:ajuste_indirecto, 'requiere un signo explícito para calcular el ajuste.') unless %w[mantener_signo invertir_signo].include?(ajuste_indirecto)
        when 'saldo_devengado_politica', 'sin_ajuste'
          errors.add(:ajuste_indirecto, 'debe ser sin_ajuste para esta clase.') unless ajuste_indirecto == 'sin_ajuste'
        when 'reclasificacion_politica', 'reclasificacion_no_operativa'
          errors.add(:ajuste_indirecto, 'no aplica; el sistema revierte el impacto de resultado.') if ajuste_indirecto.present?
        else
          errors.add(:clase_ajuste, 'es obligatoria para el método indirecto.')
        end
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
