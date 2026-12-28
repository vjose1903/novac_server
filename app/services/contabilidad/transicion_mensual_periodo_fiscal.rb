module Contabilidad
  class TransicionMensualPeriodoFiscal
    MESES = Mes::NUMBERS.sort_by { |_nombre, numero| numero }.map { |nombre, _numero| nombre.to_s }.freeze
    EVENTOS_AUTOMATICOS_PENDIENTES = %w[pendiente procesando fallida].freeze

    class ErrorTransicion < StandardError; end

    def initialize(periodo_id:, mes:, accion:, actor:, motivo: nil)
      @periodo_id = periodo_id
      @mes = parse_mes!(mes)
      @accion = accion.to_s
      @actor = actor
      @motivo = motivo.to_s.strip.presence
    end

    def ejecutar
      resultado = Response.new

      PeriodoFiscal.transaction do
        Inventario::Ledger.lock! if @accion == 'close_month'
        AdvisoryLock.acquire!('periodo-fiscal-transicion-mensual')
        periodos_bloqueados = PeriodoFiscal.order(:id).lock.to_a
        periodo = periodos_bloqueados.find { |item| item.id.to_s == @periodo_id.to_s }
        raise ActiveRecord::RecordNotFound, 'No se encontró el período fiscal.' unless periodo

        detalle = DetallePeriodoFiscal.lock.find_by(periodo_fiscal_id: periodo.id)
        raise ErrorTransicion, 'El período fiscal no tiene su detalle mensual.' unless detalle

        estado_anterior = detalle[mes_label]
        validar_ejercicio!(periodo)
        validar_secuencia!(detalle)
        rango_mes(periodo)
        case @accion
        when 'open_month'
          abrir!(periodo, detalle, estado_anterior, periodos_bloqueados)
          estado_nuevo = true
        when 'close_month'
          cerrar!(periodo, detalle, estado_anterior)
          estado_nuevo = false
        when 'reopen_month'
          reabrir!(periodo, detalle, estado_anterior)
          estado_nuevo = true
        else
          raise ErrorTransicion, 'La acción mensual solicitada no es válida.'
        end

        detalle[mes_label] = estado_nuevo
        detalle.save!
        periodo.update!(is_open: true) if @accion == 'open_month' && periodo.is_open != true && @mes == 1

        transicion = ::TransicionMensualPeriodoFiscal.create!(
          periodo_fiscal: periodo,
          detalle_periodo_fiscal: detalle,
          actor: @actor,
          mes: @mes,
          accion: @accion,
          estado_anterior: estado_anterior,
          estado_nuevo: estado_nuevo,
          motivo: @motivo,
          fecha: Time.current
        )

        resultado.set_data({
          periodo_fiscal_id: periodo.id,
          mes: @mes,
          accion: @accion,
          estado_anterior: estado_anterior,
          estado_nuevo: estado_nuevo,
          is_open: periodo.is_open,
          transicion_id: transicion.id,
          declaraciones_fiscales_a_revisar: @accion == 'reopen_month' ?
            DeclaracionFiscal.where(periodo_fiscal_id: periodo.id, mes: @mes).pluck(:id) : []
        })
        resultado.add_msg('La transición mensual se realizó correctamente.')
      end

      resultado
    rescue ActiveRecord::RecordNotFound => error
      resultado_error(HTTP_STATUS_CODE[:not_found], error.message)
    rescue ErrorTransicion, ActiveRecord::RecordInvalid => error
      mensaje = error.respond_to?(:record) ? error.record.errors.full_messages.join(' ') : error.message
      resultado_error(HTTP_STATUS_CODE[:conflict], mensaje)
    end

    private

    def parse_mes!(value)
      mes = value.is_a?(Integer) ? value : Integer(value.to_s, 10)
      raise ErrorTransicion, 'El mes debe ser un número entre 1 y 12.' unless mes.between?(1, 12)

      mes
    rescue ArgumentError, TypeError
      raise ErrorTransicion, 'El mes debe ser un número entre 1 y 12.'
    end

    def mes_label
      Mes::Label.byNumber(@mes)
    end

    def validar_ejercicio!(periodo)
      raise ErrorTransicion, 'El período fiscal no está activo.' unless periodo.estado == true
      unless periodo.rango_anual_calendario?
        raise ErrorTransicion, 'El período fiscal debe cubrir enero a diciembre del mismo año.'
      end

      periodos_posteriores_activos = PeriodoFiscal.where(estado: true, is_open: true)
        .where('fecha_inicio > ?', periodo.fecha_inicio).exists?
      if periodos_posteriores_activos
        raise ErrorTransicion, 'No se puede operar sobre un período anterior mientras exista un ejercicio posterior activo.'
      end
    end

    def validar_secuencia!(detalle)
      estados = MESES.map { |mes| detalle[mes] }
      siguiente = estados.index { |estado| estado != false }
      return unless siguiente
      return if [true, nil].include?(estados[siguiente]) && estados.drop(siguiente + 1).all?(&:nil?)

      raise ErrorTransicion, 'La secuencia mensual es inconsistente. Los meses cerrados deben preceder al mes abierto y a los pendientes.'
    end

    def abrir!(periodo, detalle, estado_actual, periodos_bloqueados)
      unless periodo.is_open == true
        raise ErrorTransicion, 'Solo se puede abrir enero al iniciar un ejercicio fiscal.' unless @mes == 1
        raise ErrorTransicion, 'Enero ya fue abierto o cerrado; el ejercicio anual no se puede reiniciar.' unless estado_actual.nil?
        otro_ejercicio_abierto = periodos_bloqueados.any? do |item|
          item.id != periodo.id && item.estado == true && item.is_open == true
        end
        raise ErrorTransicion, 'Ya existe otro ejercicio fiscal abierto.' if otro_ejercicio_abierto
      end
      raise ErrorTransicion, 'Solo se puede abrir el siguiente mes pendiente.' unless estado_actual.nil?

      abiertos = meses_abiertos(detalle)
      raise ErrorTransicion, 'Debe cerrar el mes abierto antes de abrir otro.' if abiertos.any?

      siguiente = MESES.index { |mes| detalle[mes].nil? }
      unless siguiente && siguiente == @mes - 1
        raise ErrorTransicion, 'Los meses deben abrirse en orden, comenzando por el siguiente mes pendiente.'
      end
    end

    def cerrar!(periodo, detalle, estado_actual)
      raise ErrorTransicion, 'El ejercicio anual debe estar abierto para cerrar un mes.' unless periodo.is_open == true
      raise ErrorTransicion, 'Debe indicar un motivo para cerrar el mes.' if @motivo.blank?
      raise ErrorTransicion, 'Solo se puede cerrar el mes que está abierto actualmente.' unless estado_actual == true
      abiertos = meses_abiertos(detalle)
      raise ErrorTransicion, 'Solo puede existir un mes abierto para cerrar.' unless abiertos == [mes_label]

      desde, hasta = rango_mes(periodo)
      if ::ReemplazoFiscalElectronico.where(estado: 'pendiente', fecha_contable: desde..hasta).exists?
        raise ErrorTransicion, 'No se puede cerrar el mes: hay reemplazos fiscales pendientes.'
      end
      if ::ReconocimientoVentaElectronica.where(estado: 'pendiente', fecha_contable: desde..hasta).exists?
        raise ErrorTransicion, 'No se puede cerrar el mes: hay ventas electrónicas pendientes de reconocimiento contable.'
      end
      if ReservaNotaCreditoVentaFx.pendientes(fecha_desde: desde, fecha_hasta: hasta).exists?
        raise ErrorTransicion, 'No se puede cerrar el mes: hay notas de crédito FX pendientes de confirmación o aplicación fiscal.'
      end
      if ReservaNotaCreditoElectronicaLocal.where(estado: 'pendiente', fecha_contable: desde..hasta).exists?
        raise ErrorTransicion, 'No se puede cerrar el mes: hay notas electrónicas locales pendientes.'
      end
      begin
        Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte: hasta)
        RevaluacionAuxiliaresFx.new.verificar_cierre!(fecha: hasta)
      rescue Inventario::ControlCierreFaltantes::Error => error
        raise ErrorTransicion, error.message
      rescue RevaluacionAuxiliaresFx::Error => error
        raise ErrorTransicion, error.message
      end
      conciliacion_abierta = ::ConciliacionBancaria.where(estado: 'abierta')
        .where('fecha_desde <= ? AND fecha_hasta >= ?', hasta, desde).exists?
      if conciliacion_abierta
        raise ErrorTransicion, 'No se puede cerrar el mes: existe una conciliación bancaria abierta que intersecta este período.'
      end

      no_validados = CabezaAsientoContable.where(
        periodo_fiscal_id: periodo.id,
        estado: true,
        fecha_equivalente: desde..hasta
      ).where('cabezas_asientos_contables.is_validated IS DISTINCT FROM TRUE').exists?
      raise ErrorTransicion, 'No se puede cerrar el mes: hay asientos contables sin validar.' if no_validados

      eventos_pendientes = ContabilizacionAutomatica.where(fecha: desde..hasta, estado: EVENTOS_AUTOMATICOS_PENDIENTES).exists?
      if eventos_pendientes
        raise ErrorTransicion, 'No se puede cerrar el mes: hay contabilizaciones automáticas pendientes, en proceso o fallidas.'
      end

      if ConfiguracionFiscal.vigente(desde)
        fiscal = Fiscal::Conciliacion.new.call(periodo_fiscal_id: periodo.id, mes: @mes)
        if fiscal['errores'].any?
          raise ErrorTransicion, "No se puede cerrar el mes: #{fiscal['errores'].join(' ')}"
        end
      end
    rescue Fiscal::Error => error
      raise ErrorTransicion, error.message
    end

    def reabrir!(periodo, detalle, estado_actual)
      raise ErrorTransicion, 'El ejercicio anual debe estar abierto para reabrir un mes.' unless periodo.is_open == true
      raise ErrorTransicion, 'Debe indicar un motivo para reabrir el mes.' if @motivo.blank?
      raise ErrorTransicion, 'Solo se puede reabrir un mes cerrado.' unless estado_actual == false

      abiertos = meses_abiertos(detalle)
      raise ErrorTransicion, 'Debe cerrar el mes actualmente abierto antes de reabrir otro.' if abiertos.any?

      ultimo_cerrado = MESES.each_index.select { |indice| detalle[MESES[indice]] == false }.max
      unless ultimo_cerrado == @mes - 1
        raise ErrorTransicion, 'Solo se puede reabrir el último mes cerrado del ejercicio.'
      end
    end

    def meses_abiertos(detalle)
      MESES.select { |mes| detalle[mes] == true }
    end

    def rango_mes(periodo)
      unless periodo.fecha_inicio && periodo.fecha_cierre
        raise ErrorTransicion, 'El período fiscal debe tener fechas de inicio y cierre.'
      end

      fecha_inicio = Date.new(periodo.fecha_inicio.year, @mes, 1)
      fecha_fin = fecha_inicio.end_of_month
      unless periodo.fecha_inicio <= fecha_inicio && periodo.fecha_cierre >= fecha_fin
        raise ErrorTransicion, 'El mes indicado está fuera de las fechas del período fiscal.'
      end
      [fecha_inicio, fecha_fin]
    end

    def resultado_error(status, mensaje)
      resultado = Response.new
      resultado.set_status(status)
      resultado.add_msg(mensaje)
      resultado
    end
  end
end
