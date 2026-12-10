class PoliticaMonedaExtranjera < ApplicationRecord
  self.table_name = 'politicas_monedas_extranjeras'

  EVENTOS = %w[factura_venta recibo_ingreso pago_suplidor_fx conciliacion_bancaria_fx].freeze
  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual].freeze
  TRATAMIENTOS_APERTURA = %w[conservar_libro revaluar_apertura].freeze
  TRATAMIENTOS_CIERRE = %w[bloquear_diferencia ajustar_diferencia].freeze
  POLITICAS_REVERSA = %w[sin_reversa primer_dia_siguiente_periodo].freeze

  belongs_to :configuracion_moneda_extranjera, inverse_of: :politicas_monedas_extranjeras
  belongs_to :cuenta_ganancia_realizada, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_perdida_realizada, class_name: 'CuentaContable', optional: true

  validates :evento_key, inclusion: { in: EVENTOS }, uniqueness: { scope: :configuracion_moneda_extranjera_id }
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :tratamiento_apertura, inclusion: { in: TRATAMIENTOS_APERTURA }, if: :politica_bancaria_fx?
  validates :tratamiento_cierre, inclusion: { in: TRATAMIENTOS_CIERRE }, if: :politica_bancaria_fx?
  validates :politica_reversa, inclusion: { in: POLITICAS_REVERSA }, if: :politica_bancaria_fx?
  validate :cuentas_de_ganancia_y_perdida
  before_create :solo_admitir_durante_publicacion
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def cuentas_de_ganancia_y_perdida
    if evento_key == 'factura_venta'
      errors.add(:cuenta_ganancia_realizada, 'no aplica a la política de venta.') if cuenta_ganancia_realizada_id.present?
      errors.add(:cuenta_perdida_realizada, 'no aplica a la política de venta.') if cuenta_perdida_realizada_id.present?
      return
    end
    return if politica_bancaria_fx? && validar_cuentas_diferencias
    return unless %w[recibo_ingreso pago_suplidor_fx].include?(evento_key)

    unless cuenta_ganancia_realizada.present? && cuenta_perdida_realizada.present?
      errors.add(:base, 'La política requiere configurar las cuentas de ganancia y pérdida realizada.')
      return
    end
    if cuenta_ganancia_realizada_id == cuenta_perdida_realizada_id
      errors.add(:cuenta_perdida_realizada, 'debe ser distinta de la cuenta de ganancia realizada.')
    end

    { cuenta_ganancia_realizada: cuenta_ganancia_realizada, cuenta_perdida_realizada: cuenta_perdida_realizada }.each do |campo, cuenta|
      unless cuenta.estado == true && cuenta.is_control == false && cuenta.tipo == TipoGrupo.nominal
        errors.add(campo, 'debe ser una cuenta nominal activa y auxiliar posteable.')
      end
    end
  end

  def politica_bancaria_fx?
    evento_key == 'conciliacion_bancaria_fx'
  end

  def validar_cuentas_diferencias
    unless cuenta_ganancia_realizada.present? && cuenta_perdida_realizada.present?
      errors.add(:base, 'La conciliación FX requiere cuentas nominales de ganancia y pérdida no realizadas.')
      return true
    end
    if cuenta_ganancia_realizada_id == cuenta_perdida_realizada_id
      errors.add(:cuenta_perdida_realizada, 'debe ser distinta de la cuenta de ganancia no realizada.')
    end
    { cuenta_ganancia_realizada: cuenta_ganancia_realizada, cuenta_perdida_realizada: cuenta_perdida_realizada }.each do |campo, cuenta|
      unless cuenta.estado == true && cuenta.is_control == false && cuenta.tipo == TipoGrupo.nominal
        errors.add(campo, 'debe ser una cuenta nominal activa y auxiliar posteable.')
      end
    end
    errors.add(:tratamiento_apertura, 'no aplica a otras políticas FX.') unless TRATAMIENTOS_APERTURA.include?(tratamiento_apertura)
    errors.add(:tratamiento_cierre, 'no aplica a otras políticas FX.') unless TRATAMIENTOS_CIERRE.include?(tratamiento_cierre)
    errors.add(:politica_reversa, 'no aplica a otras políticas FX.') unless POLITICAS_REVERSA.include?(politica_reversa)
    false
  end

  def solo_admitir_durante_publicacion
    return if configuracion_moneda_extranjera&.publicacion_en_progreso?

    errors.add(:configuracion_moneda_extranjera, 'solo admite políticas al publicar una nueva versión completa.')
    throw(:abort)
  end

  def rechazar_mutacion
    errors.add(:base, 'Las políticas publicadas son inmutables; publique una nueva versión.')
    throw(:abort)
  end
end
