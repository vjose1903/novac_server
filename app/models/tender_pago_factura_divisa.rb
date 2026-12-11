require 'bigdecimal'

class TenderPagoFacturaDivisa < ApplicationRecord
  self.table_name = 'tenders_pago_factura_divisas'

  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual].freeze

  belongs_to :pago_factura
  belongs_to :metodo_de_pago, class_name: 'MetodoDePago'
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true
  belongs_to :configuracion_moneda_extranjera
  belongs_to :divisa_funcional, class_name: 'Divisa'
  belongs_to :cuenta_bancaria
  belongs_to :cuenta_contable, class_name: 'CuentaContable'
  belongs_to :detalle_asiento_contable
  has_many :partidas_cuentas_pagar_divisas, class_name: 'PartidaCuentaPagarDivisa',
    dependent: :restrict_with_error

  validates :divisa_codigo_snapshot, :divisa_funcional_codigo_snapshot,
    :cuenta_contable_codigo_snapshot, :banco_nombre_snapshot, :cuenta_bancaria_numero_snapshot,
    :cuenta_bancaria_descripcion_snapshot, :tipo_cuenta_bancaria_descripcion_snapshot,
    :cuenta_contable_control_codigo_snapshot, :rol_contable_snapshot,
    :fecha_operacion, :fecha_tasa, :idempotency_key, :request_fingerprint, presence: true
  validates :pago_factura_id, uniqueness: true
  validates :metodo_de_pago_id, uniqueness: true
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :configuracion_moneda_extranjera_version,
    numericality: { only_integer: true, greater_than: 0 }
  validates :importe_divisa, :tasa_aplicada, :importe_funcional,
    numericality: { greater_than: 0 }

  validate :metodo_de_pago_pertenece_al_pago
  validate :pago_y_divisas_coinciden
  validate :tasa_snapshot_coincide
  validate :importe_funcional_coincide
  validate :cuenta_bancaria_y_gl_coinciden
  validate :request_key_fingerprint_coinciden
  validate :persistencia_cxp_fx_pago_bloqueada
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def metodo_de_pago_pertenece_al_pago
    return unless metodo_de_pago && pago_factura

    unless metodo_de_pago.metodo_de_pago_able_type == PagoFactura.polymorphic_name &&
        metodo_de_pago.metodo_de_pago_able_id == pago_factura_id
      errors.add(:metodo_de_pago, 'debe pertenecer al pago de suplidor de este snapshot.')
      return
    end

    return if importe_divisa.blank? || metodo_de_pago.monto.blank?

    errors.add(:importe_divisa, 'debe coincidir con el monto del tender FX del pago.') unless
      decimal(importe_divisa, 6) == decimal(metodo_de_pago.monto, 6)
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:importe_divisa, 'no tiene un valor decimal válido.')
  end

  def pago_y_divisas_coinciden
    return unless pago_factura && divisa && divisa_funcional

    errors.add(:fecha_operacion, 'debe coincidir con la fecha efectiva del pago.') unless
      pago_factura.fecha_equivalente&.to_date == fecha_operacion&.to_date
    errors.add(:importe_divisa, 'debe coincidir con el total del pago a suplidor.') unless
      decimal(pago_factura.total, 6) == decimal(importe_divisa, 6)
    errors.add(:divisa_codigo_snapshot, 'debe coincidir con el código de divisa conservado.') unless
      divisa.code.to_s == divisa_codigo_snapshot.to_s
    errors.add(:divisa, 'el tender debe conservar una moneda distinta de la funcional.') if divisa_id == divisa_funcional_id
    errors.add(:divisa_funcional, 'debe ser la moneda funcional principal.') unless divisa_funcional.is_principal == true
    errors.add(:divisa_funcional_codigo_snapshot, 'debe coincidir con el código de moneda funcional conservado.') unless
      divisa_funcional.code.to_s == divisa_funcional_codigo_snapshot.to_s
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:importe_divisa, 'no tiene un valor decimal válido.')
  end

  def tasa_snapshot_coincide
    if fuente_tasa == 'captura_manual'
      errors.add(:tasa_cambio, 'no debe referenciar una tasa de tabla cuando la fuente es captura manual.') if tasa_cambio_id.present?
    elsif fuente_tasa == 'tasa_cambio_por_fecha'
      errors.add(:tasa_cambio, 'es obligatoria cuando la fuente es tasa de tabla.') if tasa_cambio_id.blank?
      if tasa_cambio && divisa
        errors.add(:tasa_cambio, 'debe corresponder a la divisa y fecha del snapshot.') unless
          tasa_cambio.divisa_id == divisa_id && tasa_cambio.fecha_equivalente&.to_date == fecha_tasa&.to_date
        errors.add(:tasa_aplicada, 'debe coincidir con la tasa de cambio referenciada.') unless
          decimal(tasa_cambio.valor, 10) == decimal(tasa_aplicada, 10)
      end
    end

    if configuracion_moneda_extranjera
      errors.add(:configuracion_moneda_extranjera_version, 'no coincide con la versión de configuración referenciada.') unless
        configuracion_moneda_extranjera.version == configuracion_moneda_extranjera_version
      politica = configuracion_moneda_extranjera.politicas_monedas_extranjeras.find { |item| item.evento_key == 'pago_suplidor_fx' }
      errors.add(:configuracion_moneda_extranjera, 'debe incluir la política publicada para pago FX a suplidor.') unless politica
      errors.add(:fuente_tasa, 'debe coincidir con la política versionada de pago FX a suplidor.') if
        politica && politica.fuente_tasa != fuente_tasa
    end
  rescue NoMethodError, ArgumentError, TypeError, FloatDomainError
    errors.add(:tasa_cambio, 'no contiene una fecha o tasa válida para el snapshot.')
  end

  def importe_funcional_coincide
    return if importe_divisa.blank? || tasa_aplicada.blank? || importe_funcional.blank?

    calculado = (decimal(importe_divisa, 6) * decimal(tasa_aplicada, 10)).round(6, BigDecimal::ROUND_HALF_UP)
    errors.add(:importe_funcional, 'debe coincidir con el importe extranjero al tipo aplicado en el pago.') unless
      calculado == decimal(importe_funcional, 6)
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:importe_funcional, 'no tiene un valor decimal válido.')
  end

  def cuenta_bancaria_y_gl_coinciden
    return unless cuenta_bancaria && cuenta_contable && divisa && detalle_asiento_contable

    banco = cuenta_bancaria.banco
    tipo_cuenta = cuenta_bancaria.tipo_cuenta_bancaria
    control = cuenta_contable.cuenta_control

    unless cuenta_bancaria.estado? && cuenta_bancaria.divisa_id == divisa_id &&
        cuenta_bancaria.cuenta_contable_id == cuenta_contable_id
      errors.add(:cuenta_bancaria, 'debe estar activa, usar la divisa FX del pago y conservar su cuenta contable principal.')
    end
    errors.add(:cuenta_contable_codigo_snapshot, 'no coincide con el código contable del banco.') unless
      cuenta_contable.codigo.to_s == cuenta_contable_codigo_snapshot.to_s
    errors.add(:banco_id_snapshot, 'no coincide con el banco vinculado.') unless banco_id_snapshot.to_s == cuenta_bancaria.banco_id.to_s
    errors.add(:banco_nombre_snapshot, 'no coincide con el nombre bancario al registrar el pago.') unless
      banco&.nombre.to_s == banco_nombre_snapshot.to_s
    errors.add(:cuenta_bancaria_numero_snapshot, 'no coincide con el número de cuenta al registrar el pago.') unless
      cuenta_bancaria.numero_cuenta.to_s == cuenta_bancaria_numero_snapshot.to_s
    errors.add(:cuenta_bancaria_descripcion_snapshot, 'no coincide con la descripción bancaria al registrar el pago.') unless
      cuenta_bancaria.descripcion.to_s == cuenta_bancaria_descripcion_snapshot.to_s
    errors.add(:tipo_cuenta_bancaria_descripcion_snapshot, 'no coincide con el tipo de cuenta bancaria al registrar el pago.') unless
      tipo_cuenta&.descripcion.to_s == tipo_cuenta_bancaria_descripcion_snapshot.to_s
    errors.add(:cuenta_contable_control_id_snapshot, 'no coincide con la cuenta control histórica.') unless
      control&.id.to_s == cuenta_contable_control_id_snapshot.to_s
    errors.add(:cuenta_contable_control_codigo_snapshot, 'no coincide con el código de la cuenta control histórica.') unless
      control&.codigo.to_s == cuenta_contable_control_codigo_snapshot.to_s

    elegible = cuenta_contable.estado? && cuenta_contable.is_control == false && cuenta_contable.tipo == 'R' &&
      cuenta_contable.origen == 'D' && cuenta_contable.grupo_cuenta&.grupo.to_i == 1 &&
      control&.estado? && control.is_control == true && control.grupo_cuenta_id == cuenta_contable.grupo_cuenta_id
    errors.add(:cuenta_contable, 'debe ser la cuenta auxiliar activa de activo vinculada al banco FX.') unless elegible

    linea = detalle_asiento_contable
    evento = ContabilizacionAutomatica.find_by(
      cabeza_asiento_contable_id: linea.cabeza_asiento_contable_id,
      evento_key: 'pago_suplidor_fx', origen_type: 'PagoFactura', origen_id: pago_factura_id,
      estado: 'procesada'
    )
    gl_coincide = linea.rol_contable.to_s == rol_contable_snapshot.to_s &&
      rol_contable_snapshot == 'banco_pago_suplidor_fx' &&
      linea.origen_type == 'PagoFactura' && linea.origen_id.to_s == pago_factura_id.to_s &&
      linea.cuenta_contable_auxiliar_id.to_s == cuenta_contable_id.to_s &&
      linea.cuenta_contable_control_id.to_s == cuenta_contable_control_id_snapshot.to_s &&
      decimal_lado_gl(linea.valor_credito, 6) == decimal(importe_funcional, 6) && decimal_lado_gl(linea.valor_debito, 6).zero? &&
      linea.tercero_type.to_s == tercero_type_snapshot.to_s && linea.tercero_id.to_s == tercero_id_snapshot.to_s &&
      linea.entidad_type.to_s == entidad_type_snapshot.to_s && linea.entidad_id.to_s == entidad_id_snapshot.to_s &&
      linea.cuenta_comun == cuenta_comun_snapshot && evento.present? &&
      linea.cabeza_asiento_contable&.estado == true && linea.cabeza_asiento_contable&.is_validated == true
    errors.add(:detalle_asiento_contable, 'debe ser la línea bancaria GL procesada con cuenta y dimensiones iguales al snapshot.') unless gl_coincide
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:detalle_asiento_contable, 'contiene importes GL no válidos para el tender FX.')
  end

  def request_key_fingerprint_coinciden
    anterior = self.class.find_by(idempotency_key: idempotency_key)
    return unless anterior && anterior.id != id

    mensaje = anterior.request_fingerprint.to_s == request_fingerprint.to_s ?
      'ya fue registrado; el servicio debe responder con el evento existente.' :
      'ya fue utilizado con una carga distinta.'
    errors.add(:idempotency_key, mensaje)
  end

  def decimal(value, scale)
    BigDecimal(value.to_s).round(scale, BigDecimal::ROUND_HALF_UP)
  end

  def decimal_lado_gl(value, scale)
    return BigDecimal('0') if value.nil?

    importe = BigDecimal(value.to_s)
    raise ArgumentError unless importe.finite?

    importe.round(scale, BigDecimal::ROUND_HALF_UP)
  end

  def rechazar_mutacion
    errors.add(:base, 'Los snapshots de tender CxP FX son append-only; registre una operación compensatoria.')
    throw(:abort)
  end

  def persistencia_cxp_fx_pago_bloqueada
    return if Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS

    errors.add(:base, 'Los tenders de pago FX permanecen bloqueados hasta completar la revisión integral del circuito.')
  end
end
