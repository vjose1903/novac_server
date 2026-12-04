class DetalleAsientoContable < ApplicationRecord
  MAX_VALOR_DECIMAL = BigDecimal('99999999999999.999999').freeze

  belongs_to :cabeza_asiento_contable

  belongs_to :cuenta_contable_auxiliar,  class_name: 'CuentaContable'
  belongs_to :cuenta_contable_control,   class_name: 'CuentaContable'
  belongs_to :tercero, polymorphic: true, optional: true
  belongs_to :origen, polymorphic: true, optional: true
  belongs_to :origen_detalle, polymorphic: true, optional: true
  belongs_to :entidad, polymorphic: true, optional: true
  has_one :evidencia_moneda_detalle_asiento, dependent: :restrict_with_error
  has_many :eventos_clasificacion_manual_flujo_efectivo, dependent: :nullify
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
  before_destroy :bloquear_borrado_en_conciliacion_cerrada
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

  def proteger_detalle_conciliacion_cerrada
    return unless ConciliacionBancariaMatch.activos
      .joins(partida_extracto_bancario: :conciliacion_bancaria)
      .where(detalle_asiento_contable_id: id, conciliaciones_bancarias: { estado: 'cerrada' }).exists?

    errors.add(:base, 'La línea GL está conciliada en una conciliación cerrada y no se puede editar ni eliminar.')
    throw(:abort)
  end

  def bloquear_cambio_en_conciliacion_cerrada
    mensaje = ConciliacionBancariaLock.lock_and_check_closed!(
      cuenta_ids: [cuenta_contable_auxiliar_id, cuenta_contable_auxiliar_id_in_database],
      fechas: fechas_asiento_para_lock
    )
    errors.add(:base, mensaje) if mensaje
  end

  def asegurar_lock_conciliacion_gl
    mensaje = ConciliacionBancariaLock.lock_and_check_closed!(
      cuenta_ids: [cuenta_contable_auxiliar_id, cuenta_contable_auxiliar_id_in_database],
      fechas: fechas_asiento_para_lock
    )
    return unless mensaje

    errors.add(:base, mensaje)
    throw(:abort)
  end

  def bloquear_borrado_en_conciliacion_cerrada
    mensaje = ConciliacionBancariaLock.lock_and_check_closed!(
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

  detalle_asiento_contable.cabeza_asiento_contable       = padre
  detalle_asiento_contable.efe_regla_id_solicitada = params[:regla_flujo_efectivo_id]
  detalle_asiento_contable.efe_regla_manual_presente = params.key?(:regla_flujo_efectivo_id)
  detalle_asiento_contable.valor_debito                   = params[:valor_debito]
  detalle_asiento_contable.valor_credito                  = params[:valor_credito]
  detalle_asiento_contable.cuenta_contable_auxiliar_id    = params[:cuenta_contable_auxiliar_id]
  detalle_asiento_contable.cuenta_contable_control_id     = cuenta_auxiliar.cuenta_control_id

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
