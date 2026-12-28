class EvidenciaMonedaDetalleAsiento < ApplicationRecord
  self.table_name = 'evidencias_moneda_detalles_asientos'

  FUENTES_TASA = %w[snapshot_operativo deposito_fx tasa_documento manual reversa apertura recibo_fx valor_en_libros pago_suplidor_fx].freeze

  belongs_to :detalle_asiento_contable
  belongs_to :linea_plantilla_asiento_automatico, class_name: 'LineaPlantillaAsientoAutomatico', optional: true
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true

  validates :divisa_codigo_snapshot, :fecha_tasa, presence: true
  validates :es_moneda_funcional_snapshot, inclusion: { in: [true, false] }
  validates :importe_divisa, :tasa_aplicada, numericality: { greater_than: 0 }
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :detalle_asiento_contable_id, uniqueness: true
  validate :validar_linea_plantilla_segun_fuente
  validate :bloquear_evidencia_de_apertura
  validate :tasa_funcional_es_uno
  validate :reversa_recibo_snapshot_coincide, if: -> { fuente_tasa == 'reversa' && detalle_asiento_contable&.origen_type == 'ReversionReciboIngreso' }
  validate :reversa_pago_suplidor_fx_snapshot_coincide, if: -> { fuente_tasa == 'reversa' && detalle_asiento_contable&.origen_type == 'PagoFactura' }
  validate :reversa_nota_venta_fx_snapshot_coincide, if: -> { fuente_tasa == 'reversa' && detalle_asiento_contable&.origen_type == 'Nota' }
  validate :importe_funcional_coincide_con_detalle
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def validar_linea_plantilla_segun_fuente
    if fuente_tasa == 'manual'
      errors.add(:linea_plantilla_asiento_automatico, 'no aplica a evidencia manual.') if linea_plantilla_asiento_automatico_id.present?
    elsif linea_plantilla_asiento_automatico_id.blank?
      errors.add(:linea_plantilla_asiento_automatico, 'es obligatoria para evidencia automática, reversa o documental.')
    end
  end

  def bloquear_evidencia_de_apertura
    return unless fuente_tasa == 'apertura'

    errors.add(:fuente_tasa, 'la evidencia de apertura aún no está habilitada.')
  end

  def tasa_funcional_es_uno
    return unless es_moneda_funcional_snapshot == true && tasa_aplicada.present?
    return if tasa_aplicada.to_d == BigDecimal('1')

    errors.add(:tasa_aplicada, 'debe ser 1 para la moneda funcional.')
  end

  def validar_escalas_y_rangos
    validar_decimal(:importe_divisa, 6, DetalleAsientoContable::MAX_VALOR_DECIMAL)
    validar_decimal(:tasa_aplicada, 10, BigDecimal('9999999999.9999999999'))
    validar_ajuste_redondeo
  end

  def validar_ajuste_redondeo
    ajuste = BigDecimal(ajuste_redondeo_funcional.to_s)
    unless ajuste.finite? && ajuste.round(6, BigDecimal::ROUND_HALF_UP) == ajuste &&
        (fuente_tasa == 'tasa_documento' || ajuste.zero?) && ajuste.abs <= BigDecimal('0.01')
      errors.add(:ajuste_redondeo_funcional, 'debe ser cero o un ajuste documental explícito de hasta 0.01 en moneda funcional.')
    end
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:ajuste_redondeo_funcional, 'debe ser un decimal válido.')
  end

  def validar_decimal(atributo, escala, maximo)
    valor = self[atributo]
    return if valor.blank?

    decimal = BigDecimal(valor.to_s)
    unless decimal.finite? && decimal.positive? && decimal <= maximo && decimal.round(escala, BigDecimal::ROUND_HALF_UP) == decimal
      errors.add(atributo, "debe ser positivo y usar como máximo #{escala} decimales dentro del rango permitido.")
    end
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(atributo, 'debe ser un decimal válido.')
  end

  def importe_funcional_coincide_con_detalle
    detalle = detalle_asiento_contable
    return unless detalle && importe_divisa.present? && tasa_aplicada.present?

    # A receipt reversal must preserve the carrying snapshot exactly; the
    # rounded rate is descriptive and is not a fresh currency conversion.
    return if fuente_tasa == 'reversa' && %w[ReversionReciboIngreso PagoFactura LiquidacionDeposito].include?(detalle.origen_type)

    importe_gl = detalle.valor_debito.presence || detalle.valor_credito
    return if importe_gl.blank?

    # For a CxC release, the stored rate is the carrying ratio of the ledger
    # balance. The authoritative functional amount is the exact book value
    # checked by Persistidor against the locked subledger, not amount × rounded rate.
    return if fuente_tasa == 'valor_en_libros' ||
      (fuente_tasa == 'pago_suplidor_fx' && detalle.rol_contable.to_s == 'cuenta_por_pagar_fx')

    convertido = (importe_divisa.to_d * tasa_aplicada.to_d).round(6, BigDecimal::ROUND_HALF_UP)
    esperado = convertido + ajuste_redondeo_funcional.to_d
    unless esperado == importe_gl.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      errors.add(:base, 'El importe y la tasa en divisa no coinciden con el importe funcional del detalle GL.')
    end
  end

  def reversa_recibo_snapshot_coincide
    reverso = detalle_asiento_contable
    reversion = ReversionReciboIngreso.find_by(
      id: reverso.origen_id, cabeza_asiento_reverso_id: reverso.cabeza_asiento_contable_id
    )
    originales = reversion&.cabeza_asiento_original&.detalles_asientos_contables&.includes(:evidencia_moneda_detalle_asiento)&.where(
      rol_contable: reverso.rol_contable,
      cuenta_contable_auxiliar_id: reverso.cuenta_contable_auxiliar_id,
      cuenta_contable_control_id: reverso.cuenta_contable_control_id,
      origen_detalle_type: reverso.origen_detalle_type,
      origen_detalle_id: reverso.origen_detalle_id
    )&.to_a || []
    original = originales.one? ? originales.first : nil
    evidencia_original = original&.evidencia_moneda_detalle_asiento
    detalle_invertido = original &&
      decimal_snapshot(reverso.valor_debito).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(original.valor_credito).round(6, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(reverso.valor_credito).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(original.valor_debito).round(6, BigDecimal::ROUND_HALF_UP) &&
      reverso.tercero_type == original.tercero_type && reverso.tercero_id.to_s == original.tercero_id.to_s &&
      reverso.entidad_type == original.entidad_type && reverso.entidad_id.to_s == original.entidad_id.to_s
    snapshots_iguales = evidencia_original &&
      linea_plantilla_asiento_automatico_id.to_s == evidencia_original.linea_plantilla_asiento_automatico_id.to_s &&
      divisa_id.to_s == evidencia_original.divisa_id.to_s &&
      es_moneda_funcional_snapshot == evidencia_original.es_moneda_funcional_snapshot &&
      tasa_cambio_id.to_s == evidencia_original.tasa_cambio_id.to_s &&
      divisa_codigo_snapshot.to_s == evidencia_original.divisa_codigo_snapshot.to_s &&
      fecha_tasa.to_date == evidencia_original.fecha_tasa.to_date &&
      decimal_snapshot(importe_divisa).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(evidencia_original.importe_divisa).round(6, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(tasa_aplicada).round(10, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(evidencia_original.tasa_aplicada).round(10, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(ajuste_redondeo_funcional).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(evidencia_original.ajuste_redondeo_funcional).round(6, BigDecimal::ROUND_HALF_UP)
    unless reversion && original && evidencia_original && detalle_invertido && snapshots_iguales
      errors.add(:base, 'La evidencia monetaria de reversa no conserva el snapshot de la línea original del recibo.')
    end
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La evidencia monetaria de reversa no contiene un snapshot válido del recibo original.')
  end

  def reversa_nota_venta_fx_snapshot_coincide
    reverso = detalle_asiento_contable
    evento = ContabilizacionAutomatica.find_by(evento_key: %w[nota_credito_venta nota_debito_venta], origen_type: 'Nota',
      origen_id: reverso.origen_id, revision: 1, estado: 'procesada')
    originales = evento&.cabeza_asiento_contable&.detalles_asientos_contables&.includes(:evidencia_moneda_detalle_asiento)&.where(
      rol_contable: reverso.rol_contable, cuenta_contable_auxiliar_id: reverso.cuenta_contable_auxiliar_id,
      cuenta_contable_control_id: reverso.cuenta_contable_control_id,
      origen_detalle_type: reverso.origen_detalle_type, origen_detalle_id: reverso.origen_detalle_id
    )&.to_a || []
    original = originales.one? ? originales.first : nil
    evidencia = original&.evidencia_moneda_detalle_asiento
    coincide = evento&.procesada_historicamente? && original && evidencia &&
      reverso.valor_debito.to_d == original.valor_credito.to_d && reverso.valor_credito.to_d == original.valor_debito.to_d &&
      reverso.tercero_type == original.tercero_type && reverso.tercero_id == original.tercero_id &&
      reverso.entidad_type == original.entidad_type && reverso.entidad_id == original.entidad_id &&
      linea_plantilla_asiento_automatico_id == evidencia.linea_plantilla_asiento_automatico_id &&
      divisa_id == evidencia.divisa_id && es_moneda_funcional_snapshot == evidencia.es_moneda_funcional_snapshot &&
      tasa_cambio_id == evidencia.tasa_cambio_id && divisa_codigo_snapshot == evidencia.divisa_codigo_snapshot &&
      fecha_tasa == evidencia.fecha_tasa && importe_divisa == evidencia.importe_divisa &&
      tasa_aplicada == evidencia.tasa_aplicada && ajuste_redondeo_funcional == evidencia.ajuste_redondeo_funcional
    errors.add(:base, 'La reversa FX debe conservar exactamente la evidencia de la nota original.') unless coincide
  end

  def reversa_pago_suplidor_fx_snapshot_coincide
    reverso = detalle_asiento_contable
    reversion = ReversionPagoFacturaDivisa.find_by(
      pago_factura_id: reverso.origen_id,
      cabeza_asiento_reverso_id: reverso.cabeza_asiento_contable_id
    )
    originales = reversion&.cabeza_asiento_original&.detalles_asientos_contables&.includes(:evidencia_moneda_detalle_asiento)&.where(
      rol_contable: reverso.rol_contable,
      cuenta_contable_auxiliar_id: reverso.cuenta_contable_auxiliar_id,
      cuenta_contable_control_id: reverso.cuenta_contable_control_id,
      origen_detalle_type: reverso.origen_detalle_type,
      origen_detalle_id: reverso.origen_detalle_id
    )&.to_a || []
    original = originales.one? ? originales.first : nil
    evidencia_original = original&.evidencia_moneda_detalle_asiento
    detalle_invertido = original &&
      decimal_snapshot(reverso.valor_debito).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(original.valor_credito).round(6, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(reverso.valor_credito).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(original.valor_debito).round(6, BigDecimal::ROUND_HALF_UP) &&
      reverso.tercero_type == original.tercero_type && reverso.tercero_id.to_s == original.tercero_id.to_s &&
      reverso.entidad_type == original.entidad_type && reverso.entidad_id.to_s == original.entidad_id.to_s
    snapshots_iguales = evidencia_original &&
      linea_plantilla_asiento_automatico_id.to_s == evidencia_original.linea_plantilla_asiento_automatico_id.to_s &&
      divisa_id.to_s == evidencia_original.divisa_id.to_s &&
      es_moneda_funcional_snapshot == evidencia_original.es_moneda_funcional_snapshot &&
      tasa_cambio_id.to_s == evidencia_original.tasa_cambio_id.to_s &&
      divisa_codigo_snapshot.to_s == evidencia_original.divisa_codigo_snapshot.to_s &&
      fecha_tasa.to_date == evidencia_original.fecha_tasa.to_date &&
      decimal_snapshot(importe_divisa).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(evidencia_original.importe_divisa).round(6, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(tasa_aplicada).round(10, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(evidencia_original.tasa_aplicada).round(10, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(ajuste_redondeo_funcional).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(evidencia_original.ajuste_redondeo_funcional).round(6, BigDecimal::ROUND_HALF_UP)
    unless reversion && original && evidencia_original && detalle_invertido && snapshots_iguales
      errors.add(:base, 'La evidencia monetaria de reversa no conserva el snapshot de la línea original del pago FX.')
    end
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La evidencia monetaria de reversa no contiene un snapshot válido del pago FX original.')
  end

  def decimal_snapshot(value)
    value.blank? ? BigDecimal('0') : BigDecimal(value.to_s)
  end

  before_validation :validar_escalas_y_rangos

  def rechazar_mutacion
    errors.add(:base, 'La evidencia monetaria es append-only y no se puede modificar ni eliminar.')
    throw(:abort)
  end
end
