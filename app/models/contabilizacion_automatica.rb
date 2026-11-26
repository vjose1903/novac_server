class ContabilizacionAutomatica < ApplicationRecord
  self.table_name = 'contabilizaciones_automaticas'

  ESTADOS = %w[pendiente procesando procesada fallida].freeze
  IDENTIDAD_INMUTABLE = %w[
    idempotency_key evento_key origen_type origen_id revision fingerprint
    plantilla_key plantilla_version fecha procesado_at cabeza_asiento_contable_id estado
  ].freeze

  belongs_to :cabeza_asiento_contable, optional: true, inverse_of: :contabilizacion_automatica

  validates :idempotency_key, :evento_key, :origen_type, :origen_id,
    :revision, :fingerprint, :plantilla_key, :plantilla_version, :fecha, presence: true
  validates :idempotency_key, uniqueness: true
  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validates :intentos, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :estado, inclusion: { in: ESTADOS }

  validate :proteger_identidad_procesada
  before_destroy :proteger_auditoria_procesada

  def procesada?
    estado == 'procesada'
  end

  def procesada_historicamente?
    procesado_at_in_database.present?
  end

  private

  def proteger_identidad_procesada
    return unless procesado_at_in_database.present?

    cambios_identidad = IDENTIDAD_INMUTABLE.select { |atributo| will_save_change_to_attribute?(atributo) }
    return if cambios_identidad.empty?

    errors.add(:base, 'La identidad de una contabilización procesada es inmutable.')
  end

  def proteger_auditoria_procesada
    return unless procesado_at_in_database.present?

    errors.add(:base, 'No se puede eliminar una contabilización procesada; debe conservarse su auditoría.')
    throw(:abort)
  end
end
