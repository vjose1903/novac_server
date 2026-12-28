class DetalleAsientoContable < ApplicationRecord
  MAX_VALOR_DECIMAL = BigDecimal('99999999999999.999999').freeze

  belongs_to :cabeza_asiento_contable

  belongs_to :cuenta_contable_auxiliar,  class_name: 'CuentaContable'
  belongs_to :cuenta_contable_control,   class_name: 'CuentaContable'
  belongs_to :tercero, polymorphic: true, optional: true
  belongs_to :origen, polymorphic: true, optional: true
  belongs_to :origen_detalle, polymorphic: true, optional: true
  belongs_to :entidad, polymorphic: true, optional: true
  has_one :evidencia_moneda_detalle_asiento, dependent: :restrict_with_error, autosave: true
  has_many :eventos_clasificacion_manual_flujo_efectivo, class_name: 'EventoClasificacionManualFlujoEfectivo', dependent: :nullify
  has_one :ultimo_evento_clasificacion_manual_efe, -> { order(id: :desc) },
    class_name: 'EventoClasificacionManualFlujoEfectivo', foreign_key: :detalle_asiento_contable_id

  attr_accessor :efe_regla_id_solicitada
  attr_accessor :efe_regla_manual_presente
  attr_accessor :evidencia_moneda_solicitada
  attr_accessor :linea_plantilla_id_solicitada

  validates :valor_debito,  numericality: true, allow_nil: true, allow_blank: true
  validates :valor_credito, numericality: true, allow_nil: true, allow_blank: true
  before_validation :normalizar_importes
  before_validation :bloquear_cambio_en_conciliacion_cerrada, if: :afecta_movimiento_gl?
  before_save :asegurar_lock_conciliacion_gl, if: :afecta_movimiento_gl?
  before_update :proteger_detalle_cierre_anual
  before_destroy :proteger_detalle_cierre_anual
  before_update :proteger_detalle_con_evidencia_moneda
  before_destroy :proteger_borrado_detalle_con_evidencia_moneda
  before_save :proteger_historia_apertura_contable
  before_destroy :proteger_historia_apertura_contable

  def proteger_historia_apertura_contable
    ids = [cabeza_asiento_contable_id, (cabeza_asiento_contable_id_in_database if persisted?)].compact.uniq
    asientos = CabezaAsientoContable.where(id: ids).to_a
    return unless Contabilidad::ProteccionAperturaContable.bloqueado?(asientos)

    errors.add(:base, 'La historia GL anterior a una apertura contable aprobada no se puede alterar.')
    throw(:abort)
  end
  before_update :proteger_detalle_apertura_efectivo_fx
  before_destroy :proteger_detalle_apertura_efectivo_fx
  before_update :proteger_detalle_legacy_moneda_extranjera
  before_destroy :proteger_borrado_detalle_legacy_moneda_extranjera
  before_destroy :bloquear_borrado_en_conciliacion_cerrada
  before_save :proteger_detalle_cargo_bancario
  before_destroy :proteger_detalle_cargo_bancario
  before_update :proteger_detalle_conciliacion_cerrada
  before_destroy :proteger_detalle_conciliacion_cerrada

  # Decimales autoritativos; floats se mantienen sincronizados para los lectores antiguos.
  def valor_debito
    self[:valor_debito_decimal].nil? ? self[:valor_debito] : self[:valor_debito_decimal]
  end

  def valor_debito=(value)
    normalized = normalizar_valor_decimal(value)
    self[:valor_debito_decimal] = normalized
    self[:valor_debito] = normalized
  end

  def valor_credito
    self[:valor_credito_decimal].nil? ? self[:valor_credito] : self[:valor_credito_decimal]
  end

  def valor_credito=(value)
    normalized = normalizar_valor_decimal(value)
    self[:valor_credito_decimal] = normalized
    self[:valor_credito] = normalized
  end

  def normalizar_importes
    self.valor_debito = valor_debito unless valor_debito.nil?
    self.valor_credito = valor_credito unless valor_credito.nil?
  end

  def normalizar_valor_decimal(value)
    return nil if value.nil? || (value.is_a?(String) && value.strip.empty?)

    importe = BigDecimal(value.to_s)
    return value unless importe.finite?

    # PostgreSQL round(numeric, 6) redondea los empates alejándose de cero.
    importe.round(6, BigDecimal::ROUND_HALF_UP)
  rescue ArgumentError, TypeError
    value
  end

  def otras_validaciones(params)
    cuenta_auxiliar = self.cuenta_contable_auxiliar

    if self.valor_debito.nil? == self.valor_credito.nil?
      self.errors.add(:base, 'Debe especificar un importe en débito o crédito, pero no en ambos.')
    else
      importe = self.valor_debito || self.valor_credito
      es_valido = importe.respond_to?(:finite?) && importe.finite? && importe > 0 && importe <= MAX_VALOR_DECIMAL
      self.errors.add(:base, 'El importe debe ser mayor que cero y caber en una cuenta decimal de 14 dígitos y 6 decimales.') unless es_valido
    end

    if cuenta_auxiliar&.is_control
      self.errors.add(:base, "La cuenta: #{cuenta_auxiliar.descripcion}, es control, debe de seleccionar una cuenta auxiliar.")
    end
  end

  def proteger_detalle_cierre_anual
    asiento_persistido = CabezaAsientoContable.find_by(id: cabeza_asiento_contable_id_in_database)
    return unless asiento_persistido&.cierre_anual_id_in_database.present?

    errors.add(:base, 'Los detalles de asientos de cierre anual no se pueden editar ni eliminar.')
    throw(:abort)
  end

  def proteger_detalle_cargo_bancario
    ids = [cabeza_asiento_contable_id, (cabeza_asiento_contable_id_in_database if persisted?)].compact.uniq
    return if ids.empty?
    CabezaAsientoContable.where(id: ids).order(:id).lock.load
    return unless IdentificacionCargoBancario.joins(:detalle_asiento_contable)
      .where(detalles_asientos_contables: { cabeza_asiento_contable_id: ids }).exists?

    errors.add(:base, 'El asiento respalda un cargo bancario identificado; conserve su historia.')
    throw(:abort)
  end

  def proteger_detalle_conciliacion_cerrada
    return unless ConciliacionBancariaMatch.activos
      .joins(partida_extracto_bancario: :conciliacion_bancaria)
      .where(detalle_asiento_contable_id: id, conciliaciones_bancarias: { estado: 'cerrada' }).exists?

    errors.add(:base, 'La línea GL está conciliada en una conciliación cerrada y no se puede editar ni eliminar.')
    throw(:abort)
  end

  def proteger_detalle_con_evidencia_moneda
    return unless persisted? && EvidenciaMonedaDetalleAsiento.exists?(detalle_asiento_contable_id: id)
    return if changes_to_save.keys.all? { |atributo| atributo == 'updated_at' }

    errors.add(:base, 'El detalle tiene evidencia monetaria inmutable; realice una corrección compensatoria o reversa.')
    throw(:abort)
  end

  def proteger_borrado_detalle_con_evidencia_moneda
    return unless persisted? && EvidenciaMonedaDetalleAsiento.exists?(detalle_asiento_contable_id: id)

    errors.add(:base, 'El detalle con evidencia monetaria no se puede eliminar; realice una corrección compensatoria o reversa.')
    throw(:abort)
  end

  def proteger_detalle_apertura_efectivo_fx
    return unless AperturaEfectivoDivisaDetalle.joins(:apertura_efectivo_divisa)
      .where(detalle_asiento_contable_id: id, aperturas_efectivo_divisas: { estado: 'aprobada' }).exists?

    errors.add(:base, 'La línea GL respalda una posición inicial FX aprobada; debe corregirse mediante un asiento compensatorio.')
    throw(:abort)
  end

  def proteger_detalle_legacy_moneda_extranjera
    return unless persisted? && !EvidenciaMonedaDetalleAsiento.exists?(detalle_asiento_contable_id: id)
    return unless changes_to_save.keys.any? { |atributo| atributo != 'updated_at' }
    Contabilidad::AdvisoryLock.acquire!('cuenta-bancaria-mapping')
    cuentas_afectadas = [cuenta_contable_auxiliar_id_in_database, cuenta_contable_auxiliar_id]
    return unless CuentaContable.vinculo_bancario_existente?(cuentas_afectadas)

    errors.add(:base, 'La línea legacy vinculada a una cuenta bancaria no se puede editar sin evidencia histórica; use una reversa autorizada.')
    throw(:abort)
  end

  def proteger_borrado_detalle_legacy_moneda_extranjera
    return unless persisted? && !EvidenciaMonedaDetalleAsiento.exists?(detalle_asiento_contable_id: id)
    Contabilidad::AdvisoryLock.acquire!('cuenta-bancaria-mapping')
    return unless CuentaContable.vinculo_bancario_existente?([cuenta_contable_auxiliar_id_in_database])

    errors.add(:base, 'La línea legacy vinculada a una cuenta bancaria no se puede eliminar sin evidencia histórica; use una reversa autorizada.')
    throw(:abort)
  end

  def bloquear_cambio_en_conciliacion_cerrada
    mensaje = Contabilidad::ConciliacionBancariaLock.lock_and_check_closed!(
      cuenta_ids: [cuenta_contable_auxiliar_id, cuenta_contable_auxiliar_id_in_database],
      fechas: fechas_asiento_para_lock
    )
    errors.add(:base, mensaje) if mensaje
  end

  def asegurar_lock_conciliacion_gl
    mensaje = Contabilidad::ConciliacionBancariaLock.lock_and_check_closed!(
      cuenta_ids: [cuenta_contable_auxiliar_id, cuenta_contable_auxiliar_id_in_database],
      fechas: fechas_asiento_para_lock
    )
    return unless mensaje

    errors.add(:base, mensaje)
    throw(:abort)
  end

  def bloquear_borrado_en_conciliacion_cerrada
    mensaje = Contabilidad::ConciliacionBancariaLock.lock_and_check_closed!(
      cuenta_ids: [cuenta_contable_auxiliar_id, cuenta_contable_auxiliar_id_in_database],
      fechas: fechas_asiento_para_lock
    )
    return unless mensaje

    errors.add(:base, mensaje)
    throw(:abort)
  end

  def fechas_asiento_para_lock
    header_ids = [cabeza_asiento_contable_id, cabeza_asiento_contable_id_in_database].compact.uniq
    fechas = CabezaAsientoContable.where(id: header_ids).pluck(:fecha_equivalente)
    fechas << cabeza_asiento_contable&.fecha_equivalente
    fechas
  end

  def afecta_movimiento_gl?
    new_record? || will_save_change_to_cabeza_asiento_contable_id? ||
      will_save_change_to_cuenta_contable_auxiliar_id? || will_save_change_to_valor_debito? ||
      will_save_change_to_valor_credito?
  end
  # ===================================================================================================================================================

  def self.models_includes
    includes = [
      {cuenta_contable_auxiliar: CuentaContable.models_includes},
      {cuenta_contable_control: CuentaContable.models_includes},
      {evidencia_moneda_detalle_asiento: :divisa},
      {ultimo_evento_clasificacion_manual_efe: :regla_flujo_efectivo}
    ]
    return includes
  end
  # ============================================================================================================================================

  def self.create_update(params, padre, is_save=false)
  res = Response.new

  cuenta_auxiliar = CuentaContable.find_by(id: params[:cuenta_contable_auxiliar_id], estado: true)
  unless cuenta_auxiliar && !cuenta_auxiliar.is_control
    res.add_msg('Debe seleccionar una cuenta auxiliar válida y activa.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return res
  end

  if params[:id].present?
    detalle_asiento_contable = DetalleAsientoContable.where(
      id: params[:id],
      cabeza_asiento_contable_id: padre.id
    ).first

    unless detalle_asiento_contable
      res.add_msg('El detalle no existe o no pertenece a este asiento contable.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

  else
    detalle_asiento_contable = DetalleAsientoContable.new(cabeza_asiento_contable: padre)
  end

  evidencia_previa = detalle_asiento_contable.evidencia_moneda_detalle_asiento
  evidencia_previa ||= EvidenciaMonedaDetalleAsiento.find_by(detalle_asiento_contable_id: detalle_asiento_contable.id) if detalle_asiento_contable.persisted?

  valores_gl_anteriores = {
    cuenta_contable_auxiliar_id: detalle_asiento_contable.cuenta_contable_auxiliar_id,
    valor_debito: detalle_asiento_contable.valor_debito,
    valor_credito: detalle_asiento_contable.valor_credito
  }

  detalle_asiento_contable.cabeza_asiento_contable       = padre
  detalle_asiento_contable.efe_regla_id_solicitada = params[:regla_flujo_efectivo_id]
  detalle_asiento_contable.efe_regla_manual_presente = params.key?(:regla_flujo_efectivo_id)
  detalle_asiento_contable.valor_debito                   = params[:valor_debito]
  detalle_asiento_contable.valor_credito                  = params[:valor_credito]
  detalle_asiento_contable.cuenta_contable_auxiliar_id    = params[:cuenta_contable_auxiliar_id]
  detalle_asiento_contable.cuenta_contable_control_id     = cuenta_auxiliar.cuenta_control_id

  fecha_asiento_cambio = padre.persisted? && padre.will_save_change_to_fecha_equivalente?
  cambio_gl = detalle_asiento_contable.new_record? ||
    valores_gl_anteriores[:cuenta_contable_auxiliar_id].to_s != detalle_asiento_contable.cuenta_contable_auxiliar_id.to_s ||
    !mismos_importes_gl?(valores_gl_anteriores[:valor_debito], detalle_asiento_contable.valor_debito) ||
    !mismos_importes_gl?(valores_gl_anteriores[:valor_credito], detalle_asiento_contable.valor_credito)
  evidencia_en_payload = params.key?(:evidencia_moneda) && !params[:evidencia_moneda].nil?
  Contabilidad::AdvisoryLock.acquire!('cuenta-bancaria-mapping')
  CuentaContable.bloquear_vinculos_bancarios!([valores_gl_anteriores[:cuenta_contable_auxiliar_id], cuenta_auxiliar.id])
  if evidencia_previa
    if evidencia_en_payload || cambio_gl || fecha_asiento_cambio
      res.add_msg('El detalle tiene evidencia monetaria inmutable; realice una corrección compensatoria o reversa.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    if is_save
      # El PATCH de cabecera reenvía los detalles. Preservar un detalle con
      # snapshot intacto sin ejecutar callbacks de actualización.
      res.set_data(detalle_asiento_contable)
      return res
    end
  else
    cuenta_anterior = CuentaContable.find_by(id: valores_gl_anteriores[:cuenta_contable_auxiliar_id]) if detalle_asiento_contable.persisted?
    if detalle_asiento_contable.persisted? && (cambio_gl || fecha_asiento_cambio) &&
        CuentaContable.vinculo_bancario_existente?([cuenta_anterior&.id, cuenta_auxiliar.id])
      res.add_msg('La línea legacy sin evidencia vinculada a una cuenta bancaria no se puede modificar ni re-fechar. Use una reversa autorizada o conserve el asiento intacto.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    preparar_evidencia_moneda_manual(detalle_asiento_contable, cuenta_auxiliar, params, res) if evidencia_en_payload
  end
  if res.status_valid && evidencia_previa.nil?
    validar_evidencia_moneda_requerida!(detalle_asiento_contable, cuenta_auxiliar, valores_gl_anteriores, res,
      fecha_asiento_cambio: fecha_asiento_cambio)
  end
  return res unless res.status_valid

  detalle_asiento_contable.valid?
  detalle_asiento_contable.otras_validaciones(params)
  if detalle_asiento_contable.errors.empty? && (!is_save || (is_save && detalle_asiento_contable.save!))
    res.set_data(detalle_asiento_contable)
  else
    res.add_msgs(detalle_asiento_contable.errors.to_a)
    res.set_status(HTTP_STATUS_CODE[:conflict])
  end

  return res
end

def self.divisa_funcional_configurada
  divisas = Divisa.where(estado: true, is_principal: true).to_a
  divisas.one? ? divisas.first : nil
end

def self.contexto_moneda_extranjera_o_ambiguo?(cuenta_auxiliar)
  return false unless cuenta_auxiliar

  contexto = CuentaContable.asignar_contexto_divisa_banco!([cuenta_auxiliar]).first.contexto_divisa_banco
  return true if contexto&.dig(:estado) == 'ambiguo'
  return false unless contexto&.dig(:estado) == 'unica_divisa'

  moneda_funcional = divisa_funcional_configurada
  return true unless moneda_funcional

  contexto[:divisa_id].to_s != moneda_funcional.id.to_s
end

def self.validar_evidencia_moneda_requerida!(detalle, cuenta_auxiliar, valores_anteriores, res, fecha_asiento_cambio: false)
  cambio_gl = detalle.new_record? || fecha_asiento_cambio ||
    valores_anteriores[:cuenta_contable_auxiliar_id].to_s != detalle.cuenta_contable_auxiliar_id.to_s ||
    !mismos_importes_gl?(valores_anteriores[:valor_debito], detalle.valor_debito) ||
    !mismos_importes_gl?(valores_anteriores[:valor_credito], detalle.valor_credito)
  return unless cambio_gl

  contexto = CuentaContable.asignar_contexto_divisa_banco!([cuenta_auxiliar]).first.contexto_divisa_banco
  if contexto&.dig(:estado) == 'ambiguo'
    res.add_msg('La cuenta GL está vinculada a varias divisas; separe la cuenta por divisa antes de crear o cambiar este movimiento.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end
  return unless contexto&.dig(:estado) == 'unica_divisa'

  moneda_funcional = divisa_funcional_configurada
  unless moneda_funcional
    res.add_msg('No se puede determinar la moneda funcional: debe existir exactamente una divisa activa marcada como principal antes de registrar cambios en una cuenta bancaria.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  cuenta_bancaria_divisa = Divisa.find_by(id: contexto[:divisa_id], estado: true)
  return unless cuenta_bancaria_divisa && cuenta_bancaria_divisa.id != moneda_funcional.id

  evidencia = detalle.evidencia_moneda_detalle_asiento
  if evidencia.present?
    return if evidencia.divisa_id.to_s == cuenta_bancaria_divisa.id.to_s

    res.add_msg('La evidencia monetaria debe usar la misma divisa vinculada a la cuenta bancaria de la línea.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  res.add_msg('La cuenta está vinculada a una divisa extranjera; debe enviar evidencia_moneda manual para la línea.')
  res.set_status(HTTP_STATUS_CODE[:conflict])
end

def self.mismos_importes_gl?(anterior, actual)
  return anterior.nil? && actual.nil? if anterior.nil? || actual.nil?

  BigDecimal(anterior.to_s).round(6, BigDecimal::ROUND_HALF_UP) ==
    BigDecimal(actual.to_s).round(6, BigDecimal::ROUND_HALF_UP)
rescue ArgumentError, TypeError, FloatDomainError
  false
end

def self.preparar_evidencia_moneda_manual(detalle, cuenta_auxiliar, params, res)
  payload = params[:evidencia_moneda]
  unless payload.respond_to?(:key?)
    res.add_msg('La evidencia monetaria debe enviarse como un objeto.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  fuente = payload[:fuente_tasa].to_s
  unless fuente == 'manual'
    mensaje = fuente == 'apertura' ? 'La evidencia monetaria de apertura aún no está habilitada.' : 'Los asientos manuales solo aceptan fuente_tasa manual.'
    res.add_msg(mensaje)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  divisa = Divisa.find_by(id: payload[:divisa_id], estado: true)
  if divisa.nil? || divisa.code.to_s.strip.empty?
    res.add_msg('Debe seleccionar una divisa activa con código configurado.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  moneda_funcional = divisa_funcional_configurada
  unless moneda_funcional
    res.add_msg('No se puede registrar evidencia monetaria: debe existir exactamente una divisa activa marcada como moneda funcional.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  importe = decimal_evidencia(payload[:importe_divisa])
  tasa = decimal_evidencia(payload[:tasa_aplicada])
  begin
    fecha_tasa = Date.iso8601(payload[:fecha_tasa].to_s)
  rescue ArgumentError, TypeError
    fecha_tasa = nil
  end

  unless importe && tasa && fecha_tasa
    res.add_msg('La evidencia monetaria requiere importe, tasa y fecha válidos.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  es_moneda_funcional = divisa.id == moneda_funcional.id
  if es_moneda_funcional && tasa != BigDecimal('1')
    res.add_msg('La tasa aplicada debe ser 1 cuando la divisa seleccionada es la moneda funcional.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  unless es_moneda_funcional
    contexto = CuentaContable.asignar_contexto_divisa_banco!([cuenta_auxiliar]).first.contexto_divisa_banco
    unless contexto&.dig(:estado) == 'unica_divisa' && contexto[:divisa_id].to_s == divisa.id.to_s
      mensaje = contexto&.dig(:estado) == 'ambiguo' ?
        'La cuenta GL está vinculada a bancos de varias divisas; no se puede capturar moneda extranjera de forma inequívoca.' :
        'La moneda extranjera requiere que la cuenta GL esté vinculada a una cuenta bancaria de esa misma divisa.'
      res.add_msg(mensaje)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return
    end
  end

  if detalle.evidencia_moneda_detalle_asiento.present? ||
      (detalle.persisted? && EvidenciaMonedaDetalleAsiento.exists?(detalle_asiento_contable_id: detalle.id))
    res.add_msg('El detalle ya tiene evidencia monetaria y esta no se puede reemplazar.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return
  end

  detalle.build_evidencia_moneda_detalle_asiento(
    divisa: divisa,
    divisa_codigo_snapshot: divisa.code.to_s.strip,
    es_moneda_funcional_snapshot: es_moneda_funcional,
    importe_divisa: importe,
    tasa_aplicada: tasa,
    fecha_tasa: fecha_tasa,
    fuente_tasa: 'manual'
  )
  detalle.evidencia_moneda_solicitada = payload
end

def self.decimal_evidencia(value)
  return nil if value.nil? || value.to_s.strip.empty?

  decimal = BigDecimal(value.to_s)
  decimal.finite? && decimal.positive? ? decimal : nil
rescue ArgumentError, TypeError, FloatDomainError
  nil
end

# ============================================================================================================================================

def self.validar_e_inicializar(items, grupo_cuenta)
  res_valid   = Response.new
  array_valid = []

  items.each do |item|
    res_temp  = self.create_update(item, grupo_cuenta, !item[:id].nil?)

    if res_temp.status_valid
      array_valid.push(res_temp.get_data)
    else
      return res_temp
    end
  end

  res_valid.set_data array_valid
  return res_valid
end
end
