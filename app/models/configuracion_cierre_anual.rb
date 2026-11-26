class ConfiguracionCierreAnual < ApplicationRecord
  self.table_name = 'configuraciones_cierres_anuales'

  ALCANCES_NOMINALES = %w[todas_nominales seleccion_manual].freeze

  belongs_to :cuenta_puente, class_name: 'CuentaContable'
  belongs_to :cuenta_acumulacion, class_name: 'CuentaContable'
  belongs_to :user_actualizacion, class_name: 'User'
  has_many :cuentas_nominales_cierre_anual,
    class_name: 'CuentaNominalCierreAnual', dependent: :destroy, inverse_of: :configuracion_cierre_anual
  has_many :cuentas_nominales, through: :cuentas_nominales_cierre_anual, source: :cuenta_contable

  validates :singleton_key, inclusion: { in: ['principal'] }, uniqueness: true
  validates :alcance_cuentas_nominales, inclusion: { in: ALCANCES_NOMINALES }
  validate :cuentas_cierre_validas
  validate :cuentas_nominales_validas

  private

  def cuentas_cierre_validas
    validar_auxiliar_real(cuenta_puente, :cuenta_puente)
    validar_auxiliar_real(cuenta_acumulacion, :cuenta_acumulacion)
    if cuenta_puente_id.present? && cuenta_puente_id == cuenta_acumulacion_id
      errors.add(:cuenta_acumulacion, 'debe ser distinta de la cuenta puente.')
    end
  end

  def validar_auxiliar_real(cuenta, atributo)
    unless cuenta&.estado && cuenta.is_control == false && cuenta.tipo == TipoGrupo.real
      errors.add(atributo, 'debe ser una cuenta real, activa y auxiliar.')
    end
  end

  def cuentas_nominales_validas
    seleccionadas = cuentas_nominales_cierre_anual.map(&:cuenta_contable).compact
    if alcance_cuentas_nominales == 'seleccion_manual'
      errors.add(:cuentas_nominales, 'debe seleccionar al menos una cuenta nominal.') if seleccionadas.empty?
      invalidas = seleccionadas.reject { |cuenta| cuenta.estado && cuenta.is_control == false && cuenta.tipo == TipoGrupo.nominal }
      errors.add(:cuentas_nominales, 'solo puede incluir cuentas nominales activas y auxiliares.') if invalidas.any?
    elsif seleccionadas.any?
      errors.add(:cuentas_nominales, 'no deben seleccionarse cuentas cuando el alcance incluye todas las nominales.')
    end
  end
end
