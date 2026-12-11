class OrigenConfiguracionLiquidacionDeposito < ApplicationRecord
  self.table_name = 'origenes_configuracion_liquidaciones_depositos'

  TIPOS = %w[traslado_caja cobro_vinculado otro].freeze
  MODOS_POR_TIPO = {
    'traslado_caja' => %w[cuenta_fija],
    'cobro_vinculado' => %w[cuenta_origen_vinculada],
    'otro' => %w[seleccion_documento]
  }.freeze

  belongs_to :configuracion_liquidacion_deposito, inverse_of: :origenes
  belongs_to :cuenta_contable, optional: true
  belongs_to :cuenta_ganancia_realizada_fx, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_perdida_realizada_fx, class_name: 'CuentaContable', optional: true

  validates :tipo_origen, inclusion: { in: TIPOS }
  validates :modo_contrapartida, inclusion: { in: %w[cuenta_fija cuenta_origen_vinculada seleccion_documento] }
  validates :habilitado, inclusion: { in: [true, false] }
  validates :tipo_origen, uniqueness: { scope: :configuracion_liquidacion_deposito_id }
  validate :modo_y_cuenta_coherentes
  validate :no_habilitar_cobro_sin_fuente_verificada
  validate :politica_fx_valida
  validate :rechazar_creacion_en_configuracion_publicada, on: :create
  before_update :rechazar_mutacion_si_publicada
  before_destroy :rechazar_mutacion_si_publicada

  private

  def modo_y_cuenta_coherentes
    return unless TIPOS.include?(tipo_origen)
    errors.add(:modo_contrapartida, 'no corresponde al tipo de origen.') unless MODOS_POR_TIPO.fetch(tipo_origen).include?(modo_contrapartida)
    if modo_contrapartida == 'cuenta_fija'
      errors.add(:cuenta_contable, 'es obligatoria para habilitar una contrapartida fija.') if habilitado? && !cuenta_contable
      validar_cuenta!(cuenta_contable) if cuenta_contable
      validar_activo_grupo_1!(cuenta_contable) if cuenta_contable && tipo_origen == 'traslado_caja'
    elsif cuenta_contable_id.present?
      errors.add(:cuenta_contable, 'solo se usa con el modo cuenta_fija.')
    end
  end

  def validar_cuenta!(cuenta)
    control = cuenta.cuenta_control
    unless cuenta.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.cuenta_control_id.present? &&
        control&.estado? && control.is_control && control.id == cuenta.cuenta_control_id && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
      errors.add(:cuenta_contable, 'debe ser una cuenta auxiliar real activa con su cuenta control activa.')
    end
  end

  def validar_activo_grupo_1!(cuenta)
    errors.add(:cuenta_contable, 'para traslado de caja debe ser una cuenta auxiliar de activo del grupo 1.') unless
      cuenta.origen == 'D' && cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 1
  end

  def no_habilitar_cobro_sin_fuente_verificada
    return unless tipo_origen == 'cobro_vinculado' && habilitado?
    errors.add(:habilitado, 'el origen cobro vinculado permanece bloqueado hasta verificar la cuenta de fondos del recibo contabilizado.')
  end

  def politica_fx_valida
    campos = [fuente_tasa_fx, tratamiento_valor_origen_fx, cuenta_ganancia_realizada_fx_id, cuenta_perdida_realizada_fx_id]
    return if campos.all?(&:blank?)
    if fuente_tasa_fx.present? && !%w[snapshot_deposito tasa_cambio_por_fecha captura_manual].include?(fuente_tasa_fx)
      errors.add(:fuente_tasa_fx, 'no es una fuente de tasa FX admitida.')
    end
    unless %w[conservar_valor_libros reexpresar_a_tasa_liquidacion].include?(tratamiento_valor_origen_fx)
      errors.add(:tratamiento_valor_origen_fx, 'debe indicar cómo se trata el valor de origen.')
    end
    if cuenta_ganancia_realizada_fx_id.blank? || cuenta_perdida_realizada_fx_id.blank? || cuenta_ganancia_realizada_fx_id == cuenta_perdida_realizada_fx_id
      errors.add(:base, 'La política FX requiere cuentas nominales distintas para ganancia y pérdida realizada.')
      return
    end
    [cuenta_ganancia_realizada_fx, cuenta_perdida_realizada_fx].each do |cuenta|
      unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == TipoGrupo.nominal
        errors.add(:base, 'Las cuentas de diferencias FX deben ser auxiliares nominales activas.')
      end
    end
  end

  def rechazar_mutacion_si_publicada
    return unless configuracion_liquidacion_deposito&.persisted? && configuracion_liquidacion_deposito.publicada_at_in_database.present?
    errors.add(:base, 'El origen de una configuración publicada es inmutable.')
    throw(:abort)
  end

  def rechazar_creacion_en_configuracion_publicada
    return unless configuracion_liquidacion_deposito&.publicada_at.present?
    errors.add(:base, 'No se pueden agregar orígenes a una configuración publicada; publique una nueva versión.')
  end
end
