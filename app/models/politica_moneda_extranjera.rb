class PoliticaMonedaExtranjera < ApplicationRecord
  self.table_name = 'politicas_monedas_extranjeras'

  EVENTOS = %w[factura_venta recibo_ingreso pago_suplidor_fx].freeze
  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual].freeze

  belongs_to :configuracion_moneda_extranjera, inverse_of: :politicas_monedas_extranjeras
  belongs_to :cuenta_ganancia_realizada, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_perdida_realizada, class_name: 'CuentaContable', optional: true

  validates :evento_key, inclusion: { in: EVENTOS }, uniqueness: { scope: :configuracion_moneda_extranjera_id }
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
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
