class TenderReciboDivisa < ApplicationRecord
  self.table_name = 'tenders_recibo_divisas'

  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual].freeze

  belongs_to :metodo_de_pago, class_name: 'MetodoDePago'
  belongs_to :recibos_ingreso
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true
  belongs_to :configuracion_moneda_extranjera, optional: true
  belongs_to :divisa_funcional, class_name: 'Divisa'
  belongs_to :cuenta_bancaria, class_name: 'CuentaBancaria'
  belongs_to :cuenta_contable, class_name: 'CuentaContable'
  has_many :distribuciones_tenders_aplicaciones_divisas,
    class_name: 'DistribucionTenderAplicacionDivisa', dependent: :restrict_with_error

  validates :divisa_codigo_snapshot, :divisa_funcional_codigo_snapshot, :fecha_operacion,
    :fecha_tasa, :idempotency_key, :cuenta_contable_codigo_snapshot, presence: true
  validates :idempotency_key, uniqueness: true
  validates :metodo_de_pago_id, uniqueness: true
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :configuracion_moneda_extranjera_version,
    numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :importe_divisa, :tasa_aplicada, :importe_funcional,
    numericality: { greater_than: 0 }

  validate :metodo_de_pago_pertenece_al_recibo
  validate :snapshot_funcional_presente
  validate :snapshot_configuracion_coincide
  validate :tasa_referenciada_coincide_con_fuente
  validate :importe_funcional_coincide
  validate :cuenta_bancaria_y_gl_coinciden
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def metodo_de_pago_pertenece_al_recibo
    return unless metodo_de_pago && recibos_ingreso

    unless metodo_de_pago.metodo_de_pago_able_type == RecibosIngreso.polymorphic_name &&
        metodo_de_pago.metodo_de_pago_able_id == recibos_ingreso_id
      errors.add(:metodo_de_pago, 'debe ser un tender registrado para este recibo de ingreso.')
      return
    end

    esperado = BigDecimal(metodo_de_pago.monto.to_s).round(6, BigDecimal::ROUND_HALF_UP)
    registrado = BigDecimal(importe_divisa.to_s).round(6, BigDecimal::ROUND_HALF_UP) if importe_divisa.present?
    errors.add(:importe_divisa, 'debe coincidir con el monto del método de pago.') if registrado && esperado != registrado
  rescue ArgumentError, TypeError
    errors.add(:importe_divisa, 'no tiene un valor decimal válido.')
  end

  def snapshot_funcional_presente
    return if divisa_funcional_codigo_snapshot.present?

    errors.add(:divisa_funcional_codigo_snapshot, 'debe conservar el código de la divisa funcional al momento del cobro.')
  end

  def snapshot_configuracion_coincide
    return if configuracion_moneda_extranjera_id.nil? && configuracion_moneda_extranjera_version.nil?
    return unless configuracion_moneda_extranjera

    errors.add(:configuracion_moneda_extranjera_version, 'no coincide con la versión de configuración referenciada.') unless
      configuracion_moneda_extranjera.version == configuracion_moneda_extranjera_version
  end

  def tasa_referenciada_coincide_con_fuente
    if fuente_tasa == 'captura_manual' && tasa_cambio_id.present?
      errors.add(:tasa_cambio, 'no debe referenciar una tasa de tabla cuando la fuente es captura manual.')
    elsif fuente_tasa == 'tasa_cambio_por_fecha' && tasa_cambio_id.blank?
      errors.add(:tasa_cambio, 'es obligatoria cuando la fuente es tasa de tabla.')
    elsif fuente_tasa == 'tasa_cambio_por_fecha' && tasa_cambio && divisa
      errors.add(:tasa_cambio, 'debe corresponder a la divisa y fecha del snapshot.') unless
        tasa_cambio.divisa_id == divisa_id && tasa_cambio.fecha_equivalente.to_date == fecha_tasa
      if tasa_cambio.valor.present? && tasa_aplicada.present?
        errors.add(:tasa_aplicada, 'debe coincidir con la tasa de cambio referenciada.') unless
          BigDecimal(tasa_cambio.valor.to_s).round(10, BigDecimal::ROUND_HALF_UP) ==
            BigDecimal(tasa_aplicada.to_s).round(10, BigDecimal::ROUND_HALF_UP)
      end
    end
  rescue NoMethodError, ArgumentError, TypeError
    errors.add(:tasa_cambio, 'no contiene una fecha o tasa válida para el snapshot.')
  end

  def importe_funcional_coincide
    return if importe_divisa.blank? || tasa_aplicada.blank? || importe_funcional.blank?

    calculado = (BigDecimal(importe_divisa.to_s) * BigDecimal(tasa_aplicada.to_s)).round(6, BigDecimal::ROUND_HALF_UP)
    registrado = BigDecimal(importe_funcional.to_s).round(6, BigDecimal::ROUND_HALF_UP)
    errors.add(:importe_funcional, 'debe coincidir con el importe en divisa convertido a moneda funcional.') unless calculado == registrado
  rescue ArgumentError, TypeError
    errors.add(:importe_funcional, 'no tiene un valor decimal válido.')
  end

  def cuenta_bancaria_y_gl_coinciden
    return unless cuenta_bancaria && cuenta_contable && divisa

    unless cuenta_bancaria.estado? && cuenta_bancaria.divisa_id == divisa_id &&
        cuenta_bancaria.cuenta_contable_id == cuenta_contable_id
      errors.add(:cuenta_bancaria, 'debe estar activa, usar la divisa del tender y conservar su cuenta contable principal.')
    end

    cuenta = cuenta_contable
    control = cuenta.cuenta_control
    unless cuenta.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
        cuenta.grupo_cuenta&.grupo.to_i == 1 && control&.estado? && control.is_control == true &&
        control.grupo_cuenta_id == cuenta.grupo_cuenta_id
      errors.add(:cuenta_contable, 'debe ser la cuenta auxiliar activa de activo vinculada al banco.')
    end
    errors.add(:cuenta_contable_codigo_snapshot, 'no coincide con la cuenta contable del banco.') unless
      cuenta.codigo.to_s == cuenta_contable_codigo_snapshot.to_s
  end

  def rechazar_mutacion
    errors.add(:base, 'Los snapshots de tender FX son append-only; registre un evento compensatorio.')
    throw(:abort)
  end
end
