class TransicionMensualPeriodoFiscal < ApplicationRecord
  self.table_name = 'transiciones_mensuales_periodos_fiscales'

  ACCIONES = %w[open_month close_month reopen_month].freeze

  belongs_to :periodo_fiscal
  belongs_to :detalle_periodo_fiscal
  belongs_to :actor, class_name: 'User'

  validates :accion, inclusion: { in: ACCIONES }
  validates :estado_nuevo, inclusion: { in: [true, false] }
  validates :fecha, presence: true

  before_update :bloquear_mutacion
  before_destroy :bloquear_eliminacion

  private

  def bloquear_mutacion
    errors.add(:base, 'Las transiciones mensuales son un registro de auditoría inmutable.')
    throw(:abort)
  end

  def bloquear_eliminacion
    errors.add(:base, 'Las transiciones mensuales no se pueden eliminar.')
    throw(:abort)
  end
end
