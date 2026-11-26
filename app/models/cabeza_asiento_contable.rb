class CabezaAsientoContable < ApplicationRecord
  belongs_to :usuario_creador,  class_name: 'User'
  belongs_to :usuario_anulador, class_name: 'User', optional: true
  belongs_to :periodo_fiscal

  validates :fecha_equivalente, presence: { :message => "Debe de especificar una fecha valida para la entrada de diario." }
  has_many  :detalles_asientos_contables, dependent: :destroy
  has_one   :contabilizacion_automatica, dependent: :restrict_with_error

  # ============================================================================================================================================
  def self.validate_params(params)

    begin
      res               = Response.new
      current_periodo   = PeriodoFiscal.get_open_period
      fecha_equivalente = Date.parse(params[:fecha_equivalente])

      unless current_periodo.nil?
        is_open_month   = PeriodoFiscal.is_open_month(params[:fecha_equivalente])

        if is_open_month
          res.set_data(current_periodo)
        else
          action = params[:id] ? 'actualizar' : 'realizar'
          res.add_msg("El mes: #{Mes::Label.byNumber(fecha_equivalente.month)}, está cerrado, para #{action} esta entrada de diario debe de abrirlo.")
        end

      else
        res.add_msg("Para realizar una entrada de diario, debe de existir un periodo fiscal abierto")
      end

    rescue
      res.add_msg("La fecha introducida, no es valida.")
    end

    res.set_status(HTTP_STATUS_CODE[:conflict]) unless res.get_msgs.empty?

    return res
  end

  # ===================================================================================================================================================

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
  def self.create_update_asiento_contable(params)
    res = Response.new
    CabezaAsientoContable.transaction do

      resultado_can_make        = CabezaAsientoContable.validate_params(params)
      current_periodo_fiscal    = resultado_can_make.get_data

      if resultado_can_make.status_valid
        cabeza_asiento_contable = CabezaAsientoContable.where(id: params[:id]).first_or_create

        cabeza_asiento_contable.usuario_creador_id     = get_current_user[:id]
        cabeza_asiento_contable.periodo_fiscal_id      = current_periodo_fiscal.id
        cabeza_asiento_contable.comentario             = params[:comentario]
        cabeza_asiento_contable.tipo                   = params.has_key?(:tipo) && !params[:tipo].nil? ? params[:tipo] : AsientoContable.manual
        cabeza_asiento_contable.fecha_equivalente      = params[:fecha_equivalente]
        cabeza_asiento_contable.get_sequence

        cabeza_asiento_contable.valid?

        if cabeza_asiento_contable.errors.empty?

          dependencias = [{modelo: DetalleAsientoContable, key_object: "detalles_asientos_contables", padre: cabeza_asiento_contable }]

          res = crear_actualizar_dependencias(dependencias, params) { | key_object, dependencia_data |
            cabeza_asiento_contable.detalles_asientos_contables = dependencia_data if key_object == 'detalles_asientos_contables'
          }

          balance_result = if res.status_valid
            cabeza_asiento_contable.validate_detalles_amount
          else
            res
          end
          res.add_msgs(balance_result.get_msgs) unless balance_result.status_valid || balance_result.equal?(res)

          if res.status_valid && balance_result.status_valid && cabeza_asiento_contable.save!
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

      else
        res = resultado_can_make
      end

      transaction_rollback unless res.status_valid
    end
    return res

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
