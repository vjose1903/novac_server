class CabezaAsientoContable < ApplicationRecord
  belongs_to :usuario_creador,  class_name: 'User'
  belongs_to :usuario_anulador, class_name: 'User', optional: true
  belongs_to :periodo_fiscal

  validates :fecha_equivalente, presence: { :message => "Debe de especificar una fecha valida para la entrada de diario." }
  has_many  :detalles_asientos_contables, class_name: 'DetalleAsientoContable', dependent: :destroy
  has_one   :contabilizacion_automatica, dependent: :restrict_with_error
  belongs_to :cierre_anual, optional: true

  before_update :proteger_asiento_cierre_anual
  before_destroy :proteger_asiento_cierre_anual
  before_validation :bloquear_cambio_en_conciliacion_cerrada, if: :afecta_movimientos_gl?
  before_save :asegurar_lock_conciliacion_gl, if: :afecta_movimientos_gl?
  before_save :proteger_refecha_con_detalles_monetarios_sin_evidencia, if: :cambio_fecha_equivalente?
  before_destroy :bloquear_borrado_en_conciliacion_cerrada, prepend: true
  before_update :proteger_asiento_cargo_bancario
  before_destroy :proteger_asiento_cargo_bancario
  before_update :proteger_asiento_conciliado
  before_destroy :proteger_asiento_conciliado
  before_update :proteger_desactivacion_detalles_monetarios, if: -> { will_save_change_to_estado? && estado == false }
  before_update :proteger_asiento_apertura_efectivo_fx
  before_destroy :proteger_asiento_apertura_efectivo_fx
  before_save :proteger_historia_apertura_contable
  before_destroy :proteger_historia_apertura_contable

  def proteger_historia_apertura_contable
    anterior = self.class.find_by(id: id) if persisted?
    return unless Contabilidad::ProteccionAperturaContable.bloqueado?([anterior, self])

    errors.add(:base, 'La historia GL anterior a una apertura contable aprobada no se puede alterar.')
    throw(:abort)
  end

  # ============================================================================================================================================
  def self.models_includes
    user_includes   = [:documentos_de_identidad ]
    includes = [
                 { usuario_creador: user_includes },
                 { usuario_anulador: user_includes },
                 { detalles_asientos_contables: DetalleAsientoContable.models_includes },
                 { periodo_fiscal: PeriodoFiscal.models_includes },
    ]
    return includes
  end

  # ============================================================================================================================================
  def self.create_update_asiento_contable(params, actor: nil)
    res = Response.new
    CabezaAsientoContable.transaction do
      Contabilidad::AdvisoryLock.acquire!('divisa-moneda-funcional')
      Contabilidad::AdvisoryLock.acquire!('cuenta-bancaria-mapping')
      existing = if params[:id].present?
        CabezaAsientoContable.lock.find_by(id: params[:id])
      end

      if params[:id].present? && existing.nil?
        res.add_msg('No se encontró el asiento contable que desea actualizar.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
      end

      if existing && automatico_o_procesado?(existing)
        res.add_msg('Los asientos automáticos no se pueden editar manualmente.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
      end

      tipo_solicitado = params[:tipo].presence || AsientoContable.manual
      unless tipo_solicitado == AsientoContable.manual
        res.add_msg('Este flujo solo permite crear o actualizar asientos manuales.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
      end

      begin
        fecha_destino = Date.parse(params[:fecha_equivalente].to_s)
        fechas_origen_destino = [existing&.fecha_equivalente, fecha_destino].compact
          .map { |fecha| Date.parse(fecha.to_s) }.uniq.sort
        periodos_origen_destino = fechas_origen_destino.map do |fecha|
          PeriodoFiscal.with_open_period_for!(fecha)
        end
        current_periodo_fiscal = periodos_origen_destino[fechas_origen_destino.index(fecha_destino)]
      rescue PeriodoFiscal::PeriodoCerradoError, ArgumentError, TypeError, Date::Error => error
        res.add_msg(error.message)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
      end

      cabeza_asiento_contable = existing || CabezaAsientoContable.new
      snapshot_detalles_antes = snapshot_clasificaciones_manual_efe(existing)
      cabeza_asiento_contable.usuario_creador_id = actor&.id || get_current_user[:id]
      cabeza_asiento_contable.periodo_fiscal_id = current_periodo_fiscal.id
      cabeza_asiento_contable.comentario = params[:comentario]
      cabeza_asiento_contable.tipo = tipo_solicitado
      mes_origen = existing&.fecha_equivalente&.to_date&.beginning_of_month
      mes_destino = fecha_destino.beginning_of_month
      cabeza_asiento_contable.codigo = nil if mes_origen && mes_origen != mes_destino
      cabeza_asiento_contable.fecha_equivalente = params[:fecha_equivalente]
      cabeza_asiento_contable.get_sequence
      cabeza_asiento_contable.valid?
      detalles_recibidos = nil
      bloqueo_detalles_a_quitar = nil

      if cabeza_asiento_contable.errors.empty?
        dependencias = [{modelo: DetalleAsientoContable, key_object: 'detalles_asientos_contables', padre: cabeza_asiento_contable}]
        res = crear_actualizar_dependencias(dependencias, params) do |key_object, dependencia_data|
          if key_object == 'detalles_asientos_contables'
            ids_recibidos = dependencia_data.filter_map(&:id)
            detalles_a_quitar = if existing
              DetalleAsientoContable.where(cabeza_asiento_contable_id: existing.id)
                .includes(:evidencia_moneda_detalle_asiento, :cuenta_contable_auxiliar)
                .where.not(id: ids_recibidos).to_a
            else
              []
            end
            detalle_protegido = detalles_a_quitar.find { |detalle| detalle_no_se_puede_quitar_por_moneda?(detalle) }
            if detalle_protegido
              bloqueo_detalles_a_quitar = 'No se puede quitar una línea con evidencia monetaria ni una línea bancaria legacy sin evidencia del asiento.'
            else
              detalles_recibidos = dependencia_data
              cabeza_asiento_contable.detalles_asientos_contables = dependencia_data
            end
          end
        end

        if bloqueo_detalles_a_quitar
          res.add_msg(bloqueo_detalles_a_quitar)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

        balance_result = res.status_valid ? cabeza_asiento_contable.validate_detalles_amount : res
        res.add_msgs(balance_result.get_msgs) unless balance_result.status_valid || balance_result.equal?(res)

        if res.status_valid && balance_result.status_valid && cabeza_asiento_contable.save!
          if detalles_recibidos
            Contabilidad::ClasificadorManualFlujoEfectivo.new.sincronizar!(
              asiento: cabeza_asiento_contable,
              detalles: detalles_recibidos,
              snapshot_antes: snapshot_detalles_antes,
              actor: actor || User.find_by(id: get_current_user[:id])
            )
            cabeza_asiento_contable.detalles_asientos_contables.reload
          end
          res.set_data(cabeza_asiento_contable)
          action = params[:id] ? 'actualizado' : 'creado'
          res.add_msg("Asiento Contable #{action} correctamente.")
        else
          res.set_status(HTTP_STATUS_CODE[:conflict])
          transaction_rollback
        end
      else
        res.add_msgs(cabeza_asiento_contable.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      transaction_rollback unless res.status_valid
    end
    return res
  rescue Contabilidad::ClasificadorManualFlujoEfectivo::ErrorOperacion => error
    respuesta = Response.new
    respuesta.add_msg(error.message)
    respuesta.set_status(HTTP_STATUS_CODE[:conflict])
    respuesta
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved => error
    respuesta = Response.new
    respuesta.add_msgs(error.record&.errors&.full_messages.presence || [error.message])
    respuesta.set_status(HTTP_STATUS_CODE[:conflict])
    respuesta

  end

  def self.destroy_safely(asiento, actor: nil)
    res = Response.new
    data = { deleted: false, disabled: false }.with_indifferent_access

    transaction do
      Contabilidad::AdvisoryLock.acquire!('cuenta-bancaria-mapping')
      locked = CabezaAsientoContable.lock.find_by(id: asiento.id)
      unless locked
        res.add_msg('No se encontró el asiento contable solicitado.')
        res.set_status(HTTP_STATUS_CODE[:not_found])
        transaction_rollback
      end

      if automatico_o_procesado?(locked)
        res.add_msg('Los asientos automáticos no se pueden eliminar ni desactivar.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
      end

      bloqueo_monetario = locked.bloqueo_monetario_destruccion
      if bloqueo_monetario
        res.add_msg(bloqueo_monetario)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
      end

      begin
        PeriodoFiscal.with_open_period_for!(locked.fecha_equivalente)
      rescue PeriodoFiscal::PeriodoCerradoError => error
        res.add_msg(error.message)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
      end

      begin
        snapshot_detalles = snapshot_clasificaciones_manual_efe(locked)
        transaction(requires_new: true) { locked.destroy! }
        if actor
          Contabilidad::ClasificadorManualFlujoEfectivo.new.registrar_eliminados!(snapshot_detalles, [], actor)
        end
        data[:deleted] = true
      rescue ActiveRecord::RecordNotDestroyed, ActiveRecord::DeleteRestrictionError
        locked = CabezaAsientoContable.lock.find_by!(id: asiento.id)
        locked.estado = false
        if locked.save
          data[:disabled] = true
        else
          res.add_msgs(locked.errors.full_messages)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          transaction_rollback
        end
      end

      res.set_data(data)
      res.add_msg(traducir(:borrar_un, entidad: 'modelo.cabeza_asiento_contable'))
    end

    res
  rescue StandardError => error
    res ||= Response.new
    res.add_msg(error.message.presence || 'No se pudo eliminar el asiento contable.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res
  end

  def self.automatico_o_procesado?(asiento)
    evento = asiento.contabilizacion_automatica
    asiento.tipo == AsientoContable.automatico || asiento.cierre_anual_id.present? || evento&.procesada_historicamente? || evento&.procesada?
  end

  def self.snapshot_clasificaciones_manual_efe(asiento)
    return {} unless asiento

    asiento.detalles_asientos_contables.includes(ultimo_evento_clasificacion_manual_efe: :regla_flujo_efectivo).each_with_object({}) do |detalle, snapshots|
      snapshots[detalle.id] = {
        detalle_id: detalle.id,
        cabeza_asiento_id: asiento.id,
        fecha_equivalente: asiento.fecha_equivalente&.to_date,
        cuenta_contable_id: detalle.cuenta_contable_auxiliar_id,
        valor_debito: detalle.valor_debito,
        valor_credito: detalle.valor_credito,
        ultimo_evento: detalle.ultimo_evento_clasificacion_manual_efe
      }
    end
  end

  def self.detalle_no_se_puede_quitar_por_moneda?(detalle)
    return true if detalle.evidencia_moneda_detalle_asiento.present?

    CuentaContable.vinculo_bancario_existente?([detalle.cuenta_contable_auxiliar_id])
  end

  def proteger_asiento_cierre_anual
    return unless cierre_anual_id_in_database.present?

    errors.add(:base, 'Los asientos de cierre anual no se pueden editar ni eliminar.')
    throw(:abort)
  end

  def proteger_asiento_apertura_efectivo_fx
    return unless AperturaEfectivoDivisaDetalle.joins(:apertura_efectivo_divisa)
      .joins(:detalle_asiento_contable)
      .where(detalles_asientos_contables: { cabeza_asiento_contable_id: id }, aperturas_efectivo_divisas: { estado: 'aprobada' }).exists?

    errors.add(:base, 'Este asiento respalda una posición inicial FX aprobada; debe corregirse mediante un asiento compensatorio.')
    throw(:abort)
  end

  def proteger_asiento_cargo_bancario
    return unless persisted?
    CabezaAsientoContable.where(id: id).lock.load
    return unless IdentificacionCargoBancario.joins(:detalle_asiento_contable)
      .where(detalles_asientos_contables: { cabeza_asiento_contable_id: id }).exists?

    errors.add(:base, 'El asiento respalda un cargo bancario identificado; conserve su historia.')
    throw(:abort)
  end

  def proteger_asiento_conciliado
    return unless ConciliacionBancariaMatch.activos
      .joins(:detalle_asiento_contable, partida_extracto_bancario: :conciliacion_bancaria)
      .where(detalles_asientos_contables: { cabeza_asiento_contable_id: id }, conciliaciones_bancarias: { estado: 'cerrada' }).exists?

    errors.add(:base, 'El asiento contiene líneas GL conciliadas en una conciliación cerrada y no se puede editar ni eliminar.')
    throw(:abort)
  end

  def proteger_desactivacion_detalles_monetarios
    mensaje = bloqueo_monetario_destruccion
    return unless mensaje

    errors.add(:base, mensaje)
    throw(:abort)
  end

  def bloquear_cambio_en_conciliacion_cerrada
    mensaje = Contabilidad::ConciliacionBancariaLock.lock_and_check_closed!(
      cuenta_ids: cuentas_gl_asiento,
      fechas: [fecha_equivalente_in_database, fecha_equivalente]
    )
    errors.add(:base, mensaje) if mensaje
  end

  def asegurar_lock_conciliacion_gl
    mensaje = Contabilidad::ConciliacionBancariaLock.lock_and_check_closed!(
      cuenta_ids: cuentas_gl_asiento,
      fechas: [fecha_equivalente_in_database, fecha_equivalente]
    )
    return unless mensaje

    errors.add(:base, mensaje)
    throw(:abort)
  end

  def bloquear_borrado_en_conciliacion_cerrada
    mensaje = Contabilidad::ConciliacionBancariaLock.lock_and_check_closed!(
      cuenta_ids: cuentas_gl_asiento,
      fechas: [fecha_equivalente]
    )
    return unless mensaje

    errors.add(:base, mensaje)
    throw(:abort)
  end

  def cuentas_gl_asiento
    ids = if persisted?
      DetalleAsientoContable.where(cabeza_asiento_contable_id: id).pluck(:cuenta_contable_auxiliar_id)
    else
      []
    end
    ids.concat(detalles_asientos_contables.to_a.map(&:cuenta_contable_auxiliar_id)) if association(:detalles_asientos_contables).loaded?
    ids.uniq
  end

  def afecta_movimientos_gl?
    new_record? || will_save_change_to_fecha_equivalente? || will_save_change_to_estado? || will_save_change_to_is_validated?
  end

  def cambio_fecha_equivalente?
    persisted? && will_save_change_to_fecha_equivalente?
  end

  def proteger_refecha_con_detalles_monetarios_sin_evidencia
    Contabilidad::AdvisoryLock.acquire!('cuenta-bancaria-mapping')
    registros = DetalleAsientoContable.where(cabeza_asiento_contable_id: id)
      .includes(:evidencia_moneda_detalle_asiento, :cuenta_contable_auxiliar).index_by(&:id)
    if association(:detalles_asientos_contables).loaded?
      detalles_asientos_contables.each { |detalle| registros[detalle.id] = detalle if detalle.id }
    end
    detalles = registros.values
    detalles += detalles_asientos_contables.to_a.select(&:new_record?) if association(:detalles_asientos_contables).loaded?

    detalles.each do |detalle|
      evidencia = detalle.evidencia_moneda_detalle_asiento
      if evidencia.present?
        next unless evidencia.persisted?

        errors.add(:fecha_equivalente, 'No se puede cambiar la fecha de un asiento con evidencia monetaria inmutable.')
        throw(:abort)
      end

      if CuentaContable.vinculo_bancario_existente?([detalle.cuenta_contable_auxiliar_id])
        errors.add(:fecha_equivalente, 'No se puede cambiar la fecha de un asiento con líneas bancarias legacy sin evidencia histórica; use una reversa autorizada.')
        throw(:abort)
      end
    end
  end

  def bloqueo_monetario_destruccion
    detalles = detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento, :cuenta_contable_auxiliar).to_a
    return 'El asiento contiene evidencia monetaria inmutable y no se puede eliminar ni desactivar; use una reversa.' if detalles.any? { |detalle| detalle.evidencia_moneda_detalle_asiento.present? }

    return nil unless detalles.any? { |detalle| CuentaContable.vinculo_bancario_existente?([detalle.cuenta_contable_auxiliar_id]) }

    'El asiento contiene líneas legacy vinculadas a cuentas bancarias sin evidencia histórica y no se puede eliminar ni desactivar.'
  end

  # ============================================================================================================================================
  def get_sequence
    return codigo if codigo.present?
    raise 'get_sequence debe ejecutarse dentro de una transacción.' unless self.class.connection.transaction_open?

    fecha_equivalente = self.fecha_equivalente
    start_date = fecha_equivalente.beginning_of_month
    end_date   = fecha_equivalente.end_of_month

    Contabilidad::AdvisoryLock.acquire!("asiento-contable-secuencia:#{fecha_equivalente.year}-#{fecha_equivalente.month}")

    next_secuence = CabezaAsientoContable.where(fecha_equivalente: start_date..end_date).count + 1

    year          = self.fecha_equivalente.year
    month         = self.fecha_equivalente.month



    self.codigo = "ED-#{year}-#{"%02d" % month}-#{"%03d" % next_secuence}"
  end

  # ============================================================================================================================================
  def validate_detalles_amount(detalles = detalles_asientos_contables)
    result = Response.new
    lines = detalles.to_a

    if lines.empty?
      result.add_msg('El asiento debe contener al menos una línea de débito o crédito.')
      result.set_status(HTTP_STATUS_CODE[:conflict])
      self.is_validated = false
      return result
    end

    total_debito = BigDecimal('0')
    total_credito = BigDecimal('0')

    lines.each_with_index do |detalle, index|
      debit_present = !detalle.valor_debito.nil?
      credit_present = !detalle.valor_credito.nil?

      if debit_present == credit_present
        result.add_msg("La línea #{index + 1} debe tener un importe en débito o crédito, pero no en ambos.")
        next
      end

      value = debit_present ? detalle.valor_debito : detalle.valor_credito
      amount = begin
        BigDecimal(value.to_s).round(6, BigDecimal::ROUND_HALF_UP)
      rescue ArgumentError, TypeError, FloatDomainError
        nil
      end

      if amount.nil? || !amount.finite? || amount <= 0 || amount > DetalleAsientoContable::MAX_VALOR_DECIMAL
        result.add_msg("El importe de la línea #{index + 1} debe ser un número mayor que cero.")
        next
      end

      debit_present ? total_debito += amount : total_credito += amount
    end

    if result.get_msgs.empty? && total_debito != total_credito
      result.add_msg('El total de débitos debe ser igual al total de créditos.')
    end

    unless result.get_msgs.empty?
      result.set_status(HTTP_STATUS_CODE[:conflict])
      self.is_validated = false
      return result
    end

    self.is_validated = true
    result.set_data(true)
    result
  end

  # ============================================================================================================================================

  def self.filtrarAsientos(params, pagination_params)
    res = Response.new(pagination_params)
    query         = {}
    is_validated  = params[:is_validated]
    arg           = params[:arg]
    desde         = params[:desde]
    hasta         = params[:hasta].nil? ? params[:desde] : params[:hasta]

    begin
      fecha_desde = Date.parse(desde.to_s)
      fecha_hasta = Date.parse(hasta.to_s)
    rescue ArgumentError, TypeError
      res.set_status(HTTP_STATUS_CODE[:bad_request])
      res.add_msg('Debe especificar un rango de fechas válido.')
      return res
    end

    query['fecha_equivalente'] = fecha_desde.beginning_of_day..fecha_hasta.end_of_day
    query['is_validated'] = is_validated.to_boolean unless is_validated.nil?

    search_term = "%#{CabezaAsientoContable.sanitize_sql_like(arg.to_s.strip)}%"
    asientos = CabezaAsientoContable
                 .where(query)
                 .where("lower(cabezas_asientos_contables.comentario || ' ' || cabezas_asientos_contables.codigo) LIKE lower(?) AND cabezas_asientos_contables.estado = ?", search_term, true)
                 .order('cabezas_asientos_contables.id ASC')

    if asientos.exists?
      res.set_data(asientos, {all: true})
    else
      res.set_data([])
      cantidad_registros = CabezaAsientoContable.where({estado: true}).count
      res.add_msg(cantidad_registros == 0 ? 'No existen entradas de diario registradas.' : 'No existe entrada de diario con las especificaciones introducidas')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end
end
