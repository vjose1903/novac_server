class CajaOperativa < ApplicationRecord
  belongs_to :cerrada_por, class_name: 'User', optional: true
  belongs_to :cuadre_caja, optional: true
  has_many :eventos, class_name: 'CajaOperativaEvento', dependent: :restrict_with_exception

  validates :fecha_operativa, presence: true, uniqueness: true
  validates :estado, inclusion: { in: %w[abierta cerrada] }
  validates :cerrada_at, :cerrada_por, :siguiente_fecha_laboral, presence: true, if: :cerrada?

  # The same transaction lock protects document dates and changes to the cash state.
  LOCK_KEY = 874310238

  def cerrada?
    estado == 'cerrada'
  end

  def self.lock_state!(shared: false)
    function = shared ? 'pg_advisory_xact_lock_shared' : 'pg_advisory_xact_lock'
    connection.execute("SELECT #{function}(#{LOCK_KEY})")
  end

  def self.cierre_vigente(hoy = Time.zone.today)
    where(estado: 'cerrada').where('fecha_operativa <= ? AND siguiente_fecha_laboral > ?', hoy, hoy)
      .order(fecha_operativa: :desc).first
  end

  # Existing installations may already have a submitted closing for today.
  def self.estado_actual
    hoy = Time.zone.today
    cierre_vigente(hoy) || find_by(fecha_operativa: hoy)
  end

  def self.fecha_documento(fecha_solicitada = nil)
    # Called within the document creation transaction, before saving the document.
    lock_state!(shared: true)
    hoy = Time.zone.today
    cierre = cierre_vigente(hoy)
    siguiente = cierre&.siguiente_fecha_laboral
    if cierre.nil? && !exists?(fecha_operativa: hoy) && CuadreCaja.blocks_documents_today?
      siguiente = CalendarEvent.next_working_day_after(hoy)
    end
    return hora_fecha_laboral(siguiente) if siguiente

    fecha_solicitada.presence || Time.zone.now
  end

  def self.hora_fecha_laboral(fecha)
    Time.zone.local(fecha.year, fecha.month, fecha.day, 8, 1)
  end

  def self.validar_fecha_cambio!(fecha)
    raise ArgumentError, 'Solo se puede cambiar la caja del día actual.' unless fecha == Time.zone.today
    actual = estado_actual
    if actual&.cerrada? && actual.fecha_operativa != fecha
      raise ArgumentError, 'La caja sigue cerrada hasta el siguiente día laboral.'
    end
  end

  def self.validar_reapertura!(caja, cuadre_anterior)
    cierre_legacy = !caja.persisted? && cuadre_anterior.present?
    unless caja.cerrada? || cierre_legacy
      raise ArgumentError, 'La caja no tiene un cierre operativo para reabrir.'
    end
    cuadre = caja.cuadre_caja || cuadre_anterior
    if cuadre.present? && cuadre.status != 'reopened'
      raise ArgumentError, 'Reabra primero el cuadre asociado antes de abrir la caja.'
    end
  end

  # Caller holds the exclusive lock and a transaction.
  def self.cambiar!(fecha:, accion:, usuario:, motivo: nil)
    validar_fecha_cambio!(fecha)
    caja = find_or_initialize_by(fecha_operativa: fecha)
    cuadre_anterior = CuadreCaja.blocking_for_documents_on(fecha).order(id: :desc).first
    cierre_legacy = !caja.persisted? && cuadre_anterior.present?
    if accion == 'cerrar' && caja.cerrada?
      return caja
    end
    if accion == 'abrir' && caja.cerrada?
      raise ArgumentError, 'La caja ya está cerrada. Use la opción de reapertura.'
    end
    if accion == 'reabrir'
      validar_reapertura!(caja, cuadre_anterior)
      raise ArgumentError, 'Indique el motivo de la reapertura de caja.' if motivo.to_s.strip.blank?
    end
    if cierre_legacy && accion != 'reabrir'
      raise ArgumentError, 'Ya existe un cuadre para esta fecha. Actualice la consulta.'
    end

    case accion
    when 'abrir', 'reabrir'
      return caja if caja.persisted? && !caja.cerrada? && accion == 'abrir'
      caja.assign_attributes(estado: 'abierta', cerrada_at: nil, cerrada_por: nil, siguiente_fecha_laboral: nil)
    when 'cerrar'
      caja.assign_attributes(estado: 'cerrada', cerrada_at: Time.zone.now, cerrada_por: usuario,
                             siguiente_fecha_laboral: CalendarEvent.next_working_day_after(fecha))
    else
      raise ArgumentError, 'Acción de caja inválida.'
    end
    caja.cuadre_caja ||= cuadre_anterior if cierre_legacy
    caja.save!
    caja.eventos.create!(user: usuario, accion: accion, motivo: motivo.to_s.strip.presence)
    caja
  end

  def self.payload(caja = estado_actual)
    hoy = Time.zone.today
    legacy = CuadreCaja.blocking_for_documents_on(hoy).order(id: :desc).first unless caja
    return {
      estado: 'cerrada', fecha_operativa: hoy, cerrada_at: legacy.created_at,
      siguiente_fecha_laboral: CalendarEvent.next_working_day_after(hoy), puede_reabrir: false
    } if legacy

    {
      estado: caja&.estado || 'abierta',
      fecha_operativa: caja&.fecha_operativa || Time.zone.today,
      cerrada_at: caja&.cerrada_at,
      siguiente_fecha_laboral: caja&.siguiente_fecha_laboral,
      puede_reabrir: !!(caja&.cerrada? && caja.fecha_operativa == Time.zone.today &&
        (!caja.cuadre_caja || caja.cuadre_caja.status == 'reopened'))
    }
  end
end
