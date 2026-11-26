class LineaPlantillaAsientoAutomatico < ApplicationRecord
  self.table_name = 'lineas_plantillas_asientos_automaticos'

  SELECTORES_VALIDOS = %w[cuenta_fija entidad_configurada].freeze
  LADOS_VALIDOS = %w[debito credito].freeze
  AMBITOS_VALIDOS = %w[documento detalle].freeze
  FUENTES_IMPORTE_VALIDAS = %w[total itbis descuento_valor base_neta base_bruta].freeze

  belongs_to :plantilla_asiento_automatico, inverse_of: :lineas_plantillas_asientos_automaticos
  belongs_to :cuenta_contable, optional: true
  belongs_to :configuracion_entidad_cuenta, optional: true

  validates :orden, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :plantilla_asiento_automatico_id }
  validates :concepto, :importe_key, presence: true
  validates :lado, inclusion: { in: LADOS_VALIDOS }
  validates :selector_tipo, inclusion: { in: SELECTORES_VALIDOS }
  validates :ambito, inclusion: { in: AMBITOS_VALIDOS }
  validates :omitir_si_cero, inclusion: { in: [true, false] }
  validate :importe_key_permitido, on: :publicacion
  validate :selector_completo, on: :publicacion
  validate :plantilla_editable
  before_destroy :proteger_destruccion

  private

  def importe_key_permitido
    return if FUENTES_IMPORTE_VALIDAS.include?(importe_key)

    errors.add(:importe_key, 'no es una fuente de importe permitida.')
  end

  def selector_completo
    if ambito == 'detalle' && selector_tipo == 'entidad_configurada' && selector_entidad != 'articulo'
      errors.add(:selector_entidad, 'debe ser artículo para líneas por detalle.')
    end

    case selector_tipo
    when 'cuenta_fija'
      errors.add(:cuenta_contable, 'debe ser una cuenta activa y auxiliar.') unless cuenta_contable&.estado && !cuenta_contable.is_control
      errors.add(:configuracion_entidad_cuenta, 'no aplica para cuentas fijas.') if configuracion_entidad_cuenta_id.present?
    when 'entidad_configurada'
      errors.add(:selector_entidad, 'es obligatorio para una cuenta configurada por entidad.') if selector_entidad.blank?
      errors.add(:selector_key, 'es obligatorio para una cuenta configurada por entidad.') if selector_key.blank?
      errors.add(:configuracion_entidad_cuenta, 'debe corresponder a la entidad y clave seleccionadas.') unless
        configuracion_entidad_cuenta&.entidad == selector_entidad && configuracion_entidad_cuenta&.key == selector_key
      errors.add(:cuenta_contable, 'no aplica para cuentas configuradas por entidad.') if cuenta_contable_id.present?
    end
  end

  def plantilla_editable
    if plantilla_asiento_automatico&.publicada_at_in_database.present? && (new_record? || has_changes_to_save?)
      errors.add(:base, 'No se pueden cambiar líneas de una plantilla publicada; cree una nueva versión.')
    end
  end

  def proteger_destruccion
    return unless plantilla_asiento_automatico&.publicada_at_in_database.present?
    errors.add(:base, 'No se pueden eliminar líneas de una plantilla publicada.')
    throw :abort
  end
end
