class PlantillaAsientoAutomatico < ApplicationRecord
  self.table_name = 'plantillas_asientos_automaticos'

  has_many :lineas_plantillas_asientos_automaticos,
    -> { order(:orden) }, dependent: :destroy, inverse_of: :plantilla_asiento_automatico

  validates :key, :nombre, :version, :vigente_desde, presence: true
  validates :key, uniqueness: { scope: :version }
  validates :version, numericality: { only_integer: true, greater_than: 0 }
  validate :vigencia_valida
  validate :vigencia_no_solapada
  validate :no_activar_incompleta
  validate :version_activa_inmutable, on: :update
  before_destroy :proteger_version_publicada
  before_save :registrar_publicacion

  scope :activas, -> { where(estado: true) }

  def self.vigente(key, fecha)
    fecha = fecha.to_date
    activas.where(key: key)
      .where('vigente_desde <= ?', fecha)
      .where('vigente_hasta IS NULL OR vigente_hasta >= ?', fecha)
      .order(version: :desc)
  end

  # Reglas incompletas pueden guardarse en borrador, pero el motor nunca las procesa.
  def errores_de_completitud
    errores = []
    lineas = lineas_plantillas_asientos_automaticos.to_a
    errores << 'La plantilla debe tener al menos una línea.' if lineas.empty?
    errores << 'La plantilla debe incluir al menos una línea débito y una crédito.' unless
      lineas.any? { |linea| linea.lado == 'debito' } && lineas.any? { |linea| linea.lado == 'credito' }
    lineas.each do |linea|
      linea.valid?(:publicacion)
      errores.concat(linea.errors.full_messages.map { |msg| "Línea #{linea.orden}: #{msg}" })
    end
    errores.uniq
  end

  def validar_completa!
    errores = errores_de_completitud
    raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, errores if errores.any?
    true
  end

  private

  def vigencia_valida
    errors.add(:vigente_hasta, 'debe ser igual o posterior a la fecha inicial.') if vigente_hasta && vigente_desde && vigente_hasta < vigente_desde
  end

  def vigencia_no_solapada
    return unless estado && key.present? && vigente_desde

    otras = self.class.activas.where(key: key).where.not(id: id)
    otras = otras.where('vigente_hasta IS NULL OR vigente_hasta >= ?', vigente_desde)
    otras = otras.where('vigente_desde <= ?', vigente_hasta) if vigente_hasta
    errors.add(:base, 'La vigencia se solapa con otra versión activa de esta plantilla.') if otras.exists?
  end

  def no_activar_incompleta
    return unless estado && (new_record? || will_save_change_to_estado?)
    errores_de_completitud.each { |mensaje| errors.add(:base, mensaje) }
  end

  def version_activa_inmutable
    return unless publicada_at_in_database.present?
    cambios_protegidos = changes_to_save.keys - ['estado', 'updated_at']
    return if cierre_de_vigencia_valido?(cambios_protegidos)

    errors.add(:base, 'Una versión publicada es inmutable; cree una nueva versión para cambiar la regla.') if cambios_protegidos.any?
  end

  def cierre_de_vigencia_valido?(cambios_protegidos)
    return false unless cambios_protegidos == ['vigente_hasta'] && vigente_hasta.present? && vigente_desde.present?
    return false if vigente_hasta < vigente_desde

    vigente_hasta_in_database.nil? || vigente_hasta <= vigente_hasta_in_database
  end

  def proteger_version_publicada
    return unless publicada_at_in_database.present?
    errors.add(:base, 'Una plantilla publicada no se puede eliminar.')
    throw :abort
  end

  def registrar_publicacion
    self.publicada_at ||= Time.current if estado
  end
end
