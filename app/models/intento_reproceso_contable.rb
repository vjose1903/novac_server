class IntentoReprocesoContable < ApplicationRecord
  self.table_name = 'intentos_reproceso_contable'

  belongs_to :contabilizacion_automatica, optional: true
  belongs_to :solicitud_contable_pendiente, optional: true
  belongs_to :usuario, class_name: 'User'
  belongs_to :cabeza_asiento_contable, optional: true

  validates :resultado, inclusion: { in: %w[procesado fallido] }
  before_update :impedir_modificacion
  before_destroy :impedir_modificacion

  private

  def impedir_modificacion
    errors.add(:base, 'La evidencia de reproceso es inmutable.')
    throw(:abort)
  end
end
