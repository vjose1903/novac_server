class CuentaEfectivoConfigurada < ApplicationRecord
  self.table_name = 'cuentas_efectivo_configuradas'

  CLASIFICACIONES = %w[efectivo equivalente].freeze

  belongs_to :configuracion_flujo_efectivo
  belongs_to :cuenta_contable

  validates :clasificacion, inclusion: { in: CLASIFICACIONES }
  validates :restringida, inclusion: { in: [true, false] }
  validates :cuenta_contable_id, uniqueness: { scope: :configuracion_flujo_efectivo_id }
  validate :cuenta_debe_ser_auxiliar_real
  validate :solo_admitir_cuentas_durante_publicacion_inicial

  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def cuenta_debe_ser_auxiliar_real
    return unless cuenta_contable
    return if cuenta_contable.tipo == 'R' && !cuenta_contable.is_control

    errors.add(:cuenta_contable, 'debe ser una cuenta real auxiliar; no se admiten cuentas nominales ni de control.')
  end

  def solo_admitir_cuentas_durante_publicacion_inicial
    return unless new_record?
    return if configuracion_flujo_efectivo&.new_record?
    return if configuracion_flujo_efectivo&.publicacion_en_progreso?

    errors.add(:configuracion_flujo_efectivo, 'ya está publicada; publique una nueva versión para cambiar sus cuentas.')
  end

  def rechazar_mutacion
    errors.add(:base, 'Las cuentas de una versión publicada no se pueden modificar ni eliminar.')
    throw(:abort)
  end
end
