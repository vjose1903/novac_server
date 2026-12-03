require 'bigdecimal'

module Contabilidad
  class ConciliacionBancaria
    class ErrorOperacion < StandardError; end
    MAX_VALOR_DECIMAL = BigDecimal('99999999999999.999999').freeze

    def listar(cuenta_bancaria_id: nil, estado: nil)
      relation = ::ConciliacionBancaria.includes(:partidas_extractos_bancarios)
        .order(fecha_desde: :desc, id: :desc)
      relation = relation.where(cuenta_bancaria_id: cuenta_bancaria_id) if cuenta_bancaria_id.present?
      relation = relation.where(estado: estado) if estado.present? && ::ConciliacionBancaria::ESTADOS.include?(estado)
      relation.map { |conciliacion| serializar(conciliacion) }
    end

    def consultar(id)
      serializar(::ConciliacionBancaria.includes(partidas_extractos_bancarios: { conciliaciones_bancarias_matches: :detalle_asiento_contable }).find(id))
    end

    def candidatos(id)
      conciliacion = ::ConciliacionBancaria.find(id)
      ya_emparejados = ::ConciliacionBancariaMatch.activos.select(:detalle_asiento_contable_id)
      ::DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: conciliacion.cuenta_contable_id)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, periodo_fiscal_id: conciliacion.periodo_fiscal_id,
          fecha_equivalente: conciliacion.fecha_desde..conciliacion.fecha_hasta })
        .where.not(id: ya_emparejados)
        .order('cabezas_asientos_contables.fecha_equivalente, cabezas_asientos_contables.codigo, detalles_asientos_contables.id')
        .map do |detalle|
          cabeza = detalle.cabeza_asiento_contable
          { id: detalle.id, cabeza_asiento_contable_id: cabeza.id, codigo_asiento: cabeza.codigo,
            fecha: cabeza.fecha_equivalente, comentario: cabeza.comentario,
            debito: decimal_string(detalle.valor_debito || 0), credito: decimal_string(detalle.valor_credito || 0),
            monto_firmado: decimal_string(monto_firmado(detalle)) }
        end
    end

    def crear!(atributos:, actor:)
      ::ConciliacionBancaria.transaction do
        cuenta_bancaria = ::CuentaBancaria.lock.includes(:divisa, :cuenta_contable).find(atributos.fetch(:cuenta_bancaria_id))
        fecha_desde = fecha!(atributos.fetch(:fecha_desde), 'fecha_desde')
        fecha_hasta = fecha!(atributos.fetch(:fecha_hasta), 'fecha_hasta')
        saldo_inicial = decimal!(atributos.fetch(:saldo_inicial_extracto), 'saldo_inicial_extracto')
        saldo_final = decimal!(atributos.fetch(:saldo_final_extracto), 'saldo_final_extracto')
        validar_rango!(fecha_desde, fecha_hasta)
        validar_cuenta_funcional!(cuenta_bancaria)

        # Serializa aperturas de conciliación por cuenta antes de tomar locks fiscales.
        existentes = ::ConciliacionBancaria.where(cuenta_bancaria_id: cuenta_bancaria.id).where.not(estado: 'cancelada')
          .order(fecha_hasta: :desc).lock.to_a
        raise ErrorOperacion, 'La cuenta bancaria ya tiene una conciliación abierta.' if existentes.any? { |item| item.estado == 'abierta' }
        raise ErrorOperacion, 'El rango se solapa con una conciliación existente.' if existentes.any? { |item| item.fecha_desde <= fecha_hasta && item.fecha_hasta >= fecha_desde }

        anterior = existentes.select { |item| item.estado == 'cerrada' }.max_by(&:fecha_hasta)
        if anterior
          raise ErrorOperacion, 'El siguiente rango debe iniciar el día posterior a la última conciliación cerrada.' unless fecha_desde == anterior.fecha_hasta + 1
          raise ErrorOperacion, 'El saldo inicial debe coincidir con el saldo final de la conciliación anterior.' unless iguales?(saldo_inicial, anterior.saldo_final_extracto)
        end

        periodo = validar_periodo_abierto!(fecha_desde, fecha_hasta)
        lock_error = ConciliacionBancariaLock.lock_and_check_closed!(
          cuenta_ids: [cuenta_bancaria.cuenta_contable_id], fechas: [fecha_desde, fecha_hasta]
        )
        raise ErrorOperacion, lock_error if lock_error

        saldo_libro_inicio = saldo_libro(cuenta_bancaria.cuenta_contable_id, fecha_desde - 1)
        raise ErrorOperacion, 'El saldo inicial del extracto no coincide con el saldo GL validado a la fecha de apertura.' unless iguales?(saldo_inicial, saldo_libro_inicio)

        conciliacion = ::ConciliacionBancaria.create!(
          cuenta_bancaria: cuenta_bancaria,
          divisa: cuenta_bancaria.divisa,
          cuenta_contable: cuenta_bancaria.cuenta_contable,
          periodo_fiscal: periodo,
          usuario_creador: actor,
          fecha_desde: fecha_desde,
          fecha_hasta: fecha_hasta,
          saldo_inicial_extracto: saldo_inicial,
          saldo_final_extracto: saldo_final,
          saldo_libro_apertura_snapshot: saldo_libro_inicio,
          estado: 'abierta',
          cuenta_bancaria_descripcion_snapshot: cuenta_bancaria.descripcion.to_s,
          numero_cuenta_snapshot: cuenta_bancaria.numero_cuenta.to_s,
          divisa_codigo_snapshot: cuenta_bancaria.divisa.code.to_s,
          cuenta_contable_codigo_snapshot: cuenta_bancaria.cuenta_contable.codigo.to_s,
          cuenta_contable_descripcion_snapshot: cuenta_bancaria.cuenta_contable.descripcion.to_s,
          periodo_fecha_inicio_snapshot: periodo.fecha_inicio,
          periodo_fecha_cierre_snapshot: periodo.fecha_cierre
        )
        serializar(conciliacion)
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, error.message
    rescue KeyError => error
      raise ErrorOperacion, "Falta el campo requerido: #{error.key}."
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    def agregar_partida!(conciliacion_id:, atributos:, actor:)
      ::ConciliacionBancaria.transaction do
        conciliacion = ::ConciliacionBancaria.lock.find(conciliacion_id)
        exigir_abierta!(conciliacion)
        fecha = fecha!(atributos.fetch(:fecha), 'fecha')
        raise ErrorOperacion, 'La fecha de la partida está fuera del rango conciliado.' unless (conciliacion.fecha_desde..conciliacion.fecha_hasta).cover?(fecha)
        partida = conciliacion.partidas_extractos_bancarios.create!(
          usuario_creador: actor,
          fecha: fecha,
          referencia: atributos.fetch(:referencia).to_s.strip,
          descripcion: atributos.fetch(:descripcion).to_s.strip,
          monto: decimal!(atributos.fetch(:monto), 'monto')
        )
        { partida: serializar_partida(partida), conciliacion_id: conciliacion.id }
      end
    rescue KeyError => error
      raise ErrorOperacion, "Falta el campo requerido: #{error.key}."
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    def emparejar!(conciliacion_id:, partida_id:, detalle_id:, actor:)
      ::ConciliacionBancaria.transaction do
        conciliacion = ::ConciliacionBancaria.lock.find(conciliacion_id)
        exigir_abierta!(conciliacion)
        partida = conciliacion.partidas_extractos_bancarios.lock.find(partida_id)
        raise ErrorOperacion, 'La partida del extracto ya tiene un match activo.' if partida.conciliaciones_bancarias_matches.activos.exists?

        detalle = ::DetalleAsientoContable.lock.includes(:cabeza_asiento_contable).find(detalle_id)
        cabeza = detalle.cabeza_asiento_contable
        validar_detalle_emparejable!(conciliacion, partida, detalle, cabeza)
        match = ::ConciliacionBancariaMatch.create!(
          partida_extracto_bancario: partida,
          detalle_asiento_contable: detalle,
          usuario: actor,
          monto_snapshot: monto_firmado(detalle),
          fecha_extracto_snapshot: partida.fecha,
          fecha_libro_snapshot: cabeza.fecha_equivalente,
          referencia_snapshot: partida.referencia,
          codigo_asiento_snapshot: cabeza.codigo.to_s
        )
        serializar_match(match)
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    def desvincular!(conciliacion_id:, partida_id:, actor:)
      ::ConciliacionBancaria.transaction do
        conciliacion = ::ConciliacionBancaria.lock.find(conciliacion_id)
        exigir_abierta!(conciliacion)
        partida = conciliacion.partidas_extractos_bancarios.lock.find(partida_id)
        match = partida.conciliaciones_bancarias_matches.activos.lock.first
        raise ErrorOperacion, 'La partida no tiene un match activo.' unless match
        match.update!(desvinculado_at: Time.current, usuario_desvinculador: actor)
        serializar_match(match)
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    def cancelar!(id:, actor:, motivo:)
      texto_motivo = motivo.to_s.strip
      raise ErrorOperacion, 'Debe indicar el motivo de cancelación.' if texto_motivo.blank?
      raise ErrorOperacion, 'El motivo de cancelación no puede exceder 500 caracteres.' if texto_motivo.length > 500

      ::ConciliacionBancaria.transaction do
        conciliacion_previa = ::ConciliacionBancaria.find(id)
        banco = ::CuentaBancaria.lock.find(conciliacion_previa.cuenta_bancaria_id)
        conciliacion = ::ConciliacionBancaria.lock.find(id)
        unless conciliacion.cuenta_bancaria_id == banco.id
          raise ErrorOperacion, 'La cuenta bancaria asociada cambió mientras se bloqueaba la conciliación.'
        end
        exigir_abierta!(conciliacion)
        ::PeriodoFiscal.lock.find(conciliacion.periodo_fiscal_id)

        matches_activos = ::ConciliacionBancariaMatch.activos
          .joins(:partida_extracto_bancario)
          .where(partidas_extractos_bancarios: { conciliacion_bancaria_id: conciliacion.id })
          .order(:id).lock.to_a
        momento_cancelacion = Time.current
        matches_activos.each do |match|
          match.update!(desvinculado_at: momento_cancelacion, usuario_desvinculador: actor)
        end

        conciliacion.cancelacion_auditada_en_proceso = true
        conciliacion.update!(
          estado: 'cancelada', usuario_cancelador: actor,
          cancelada_at: momento_cancelacion, motivo_cancelacion: texto_motivo
        )
        serializar(conciliacion.reload)
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    def cerrar!(id:, actor:)
      ::ConciliacionBancaria.transaction do
        conciliacion_previa = ::ConciliacionBancaria.find(id)
        banco = ::CuentaBancaria.lock.find(conciliacion_previa.cuenta_bancaria_id)
        conciliacion = ::ConciliacionBancaria.lock.find(id)
        unless conciliacion.cuenta_bancaria_id == banco.id
          raise ErrorOperacion, 'La cuenta bancaria asociada cambió mientras se bloqueaba la conciliación.'
        end
        exigir_abierta!(conciliacion)
        validar_cuenta_funcional!(banco)
        periodo = validar_periodo_abierto!(conciliacion.fecha_desde, conciliacion.fecha_hasta)
        unless periodo.id == conciliacion.periodo_fiscal_id && periodo.fecha_inicio == conciliacion.periodo_fecha_inicio_snapshot &&
            periodo.fecha_cierre == conciliacion.periodo_fecha_cierre_snapshot
          raise ErrorOperacion, 'El período fiscal asociado a la conciliación cambió desde su apertura.'
        end
        validar_snapshot_cuenta!(conciliacion, banco)
        lock_error = ConciliacionBancariaLock.lock_and_check_closed!(
          cuenta_ids: [conciliacion.cuenta_contable_id], fechas: [conciliacion.fecha_desde, conciliacion.fecha_hasta]
        )
        raise ErrorOperacion, lock_error if lock_error
        periodo_inconsistente = movimientos_gl(conciliacion.cuenta_contable_id, conciliacion.fecha_desde, conciliacion.fecha_hasta)
          .where('cabezas_asientos_contables.periodo_fiscal_id IS DISTINCT FROM ?', conciliacion.periodo_fiscal_id).exists?
        raise ErrorOperacion, 'Hay líneas GL del intervalo asociadas a otro período fiscal; corríjalas antes de conciliar.' if periodo_inconsistente

        partidas = conciliacion.partidas_extractos_bancarios.includes(:conciliaciones_bancarias_matches).to_a
        sin_match = partidas.reject { |partida| partida.conciliaciones_bancarias_matches.any?(&:activo?) }
        raise ErrorOperacion, "No se puede cerrar: hay #{sin_match.length} partida(s) del extracto sin emparejar." if sin_match.any?
        partidas.each do |partida|
          match = partida.conciliaciones_bancarias_matches.find(&:activo?)
          detalle = match&.detalle_asiento_contable
          cabeza = detalle&.cabeza_asiento_contable
          unless detalle && cabeza&.estado? && cabeza.is_validated? &&
              detalle.cuenta_contable_auxiliar_id == conciliacion.cuenta_contable_id &&
              cabeza.fecha_equivalente && (conciliacion.fecha_desde..conciliacion.fecha_hasta).cover?(cabeza.fecha_equivalente) &&
              cabeza.periodo_fiscal_id == conciliacion.periodo_fiscal_id &&
              iguales?(monto_firmado(detalle), partida.monto)
            raise ErrorOperacion, "El match de la partida #{partida.referencia} cambió o dejó de estar validado; revise la línea GL antes del cierre."
          end
        end

        total_extracto = conciliacion.saldo_inicial_extracto.to_d + partidas.sum { |partida| partida.monto.to_d }
        raise ErrorOperacion, 'El saldo final no coincide con el saldo inicial más los movimientos del extracto.' unless iguales?(total_extracto, conciliacion.saldo_final_extracto)

        libro_inicio = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_desde - 1)
        raise ErrorOperacion, 'El saldo inicial ya no coincide con el saldo GL validado; revise cambios posteriores a la apertura.' unless iguales?(libro_inicio, conciliacion.saldo_inicial_extracto)
        raise ErrorOperacion, 'El saldo GL de apertura cambió desde que se abrió la conciliación.' unless iguales?(libro_inicio, conciliacion.saldo_libro_apertura_snapshot)
        libro_final = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_hasta)
        matches_activos = ::ConciliacionBancariaMatch.activos
          .joins(:partida_extracto_bancario)
          .where(partidas_extractos_bancarios: { conciliacion_bancaria_id: conciliacion.id })
        detalle_ids = matches_activos.select(:detalle_asiento_contable_id)
        movimientos_libro = movimientos_gl(conciliacion.cuenta_contable_id, conciliacion.fecha_desde, conciliacion.fecha_hasta)
        transito = movimientos_libro.where.not(detalles_asientos_contables: { id: detalle_ids }).sum(SIGNED_AMOUNT_SQL).to_d
        saldo_banco_ajustado = conciliacion.saldo_final_extracto.to_d + transito
        diferencia = saldo_banco_ajustado - libro_final
        raise ErrorOperacion, "La conciliación no cuadra. Diferencia entre banco ajustado y saldo libro: #{diferencia.to_s('F')}. No se generó ningún ajuste." unless iguales?(saldo_banco_ajustado, libro_final)

        conciliacion.update!(
          estado: 'cerrada', usuario_cerrador: actor, cerrada_at: Time.current,
          saldo_libro_inicial: libro_inicio, saldo_libro_final: libro_final,
          movimientos_gl_transito: transito, saldo_banco_ajustado: saldo_banco_ajustado,
          diferencia_cierre: diferencia
        )
        serializar(conciliacion.reload)
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    private

    SIGNED_AMOUNT_SQL = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric - COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'.freeze

    def validar_detalle_emparejable!(conciliacion, partida, detalle, cabeza)
      raise ErrorOperacion, 'El asiento de la línea GL debe estar activo y validado.' unless cabeza&.estado? && cabeza.is_validated?
      raise ErrorOperacion, 'La línea GL no pertenece a la cuenta bancaria conciliada.' unless detalle.cuenta_contable_auxiliar_id == conciliacion.cuenta_contable_id
      raise ErrorOperacion, 'La fecha de la línea GL está fuera del rango conciliado.' unless cabeza.fecha_equivalente && (conciliacion.fecha_desde..conciliacion.fecha_hasta).cover?(cabeza.fecha_equivalente)
      raise ErrorOperacion, 'El asiento de la línea GL pertenece a otro período fiscal.' unless cabeza.periodo_fiscal_id == conciliacion.periodo_fiscal_id
      raise ErrorOperacion, 'La línea GL no tiene un único importe válido.' if detalle.valor_debito.nil? == detalle.valor_credito.nil?
      raise ErrorOperacion, 'El importe de la partida no coincide exactamente con la línea GL seleccionada.' unless iguales?(monto_firmado(detalle), partida.monto)
      raise ErrorOperacion, 'La línea GL ya está emparejada en otra conciliación abierta o cerrada.' if ::ConciliacionBancariaMatch.activos.exists?(detalle_asiento_contable_id: detalle.id)
    end

    def validar_rango!(desde, hasta)
      raise ErrorOperacion, 'La fecha inicial debe ser igual o anterior a la fecha final.' if desde > hasta
      raise ErrorOperacion, 'La conciliación debe estar dentro de un solo período fiscal.' unless ::PeriodoFiscal.where(estado: true, is_open: true).where('fecha_inicio <= ? AND fecha_cierre >= ?', desde, hasta).one?
    end

    def validar_periodo_abierto!(desde, hasta)
      periodo_inicio = ::PeriodoFiscal.with_open_period_for!(desde)
      periodo_fin = ::PeriodoFiscal.with_open_period_for!(hasta)
      raise ErrorOperacion, 'El intervalo debe estar contenido en un único período fiscal abierto.' unless periodo_inicio.id == periodo_fin.id
      fecha = desde.beginning_of_month
      while fecha <= hasta
        check_date = [fecha, desde].max
        raise ErrorOperacion, 'El intervalo incluye un mes fiscal cerrado.' unless ::PeriodoFiscal.with_open_period_for!(check_date).id == periodo_inicio.id
        fecha = fecha.next_month.beginning_of_month
      end
      periodo_inicio
    end

    def validar_cuenta_funcional!(banco)
      raise ErrorOperacion, 'La cuenta bancaria no está activa.' unless banco.estado?
      raise ErrorOperacion, 'La cuenta bancaria debe usar la moneda funcional (divisa principal).' unless banco.divisa&.estado? && banco.divisa.is_principal
      raise ErrorOperacion, 'La cuenta bancaria debe tener una cuenta GL auxiliar activa.' unless banco.cuenta_contable&.estado? && !banco.cuenta_contable.is_control
      raise ErrorOperacion, 'La cuenta bancaria no tiene cuenta GL asociada.' if banco.cuenta_contable_id.blank?
    end

    def validar_snapshot_cuenta!(conciliacion, banco)
      unless banco.divisa_id == conciliacion.divisa_id && banco.cuenta_contable_id == conciliacion.cuenta_contable_id &&
          banco.descripcion.to_s == conciliacion.cuenta_bancaria_descripcion_snapshot && banco.numero_cuenta.to_s == conciliacion.numero_cuenta_snapshot &&
          banco.divisa.code.to_s == conciliacion.divisa_codigo_snapshot &&
          banco.cuenta_contable.codigo.to_s == conciliacion.cuenta_contable_codigo_snapshot &&
          banco.cuenta_contable.descripcion.to_s == conciliacion.cuenta_contable_descripcion_snapshot
        raise ErrorOperacion, 'La cuenta bancaria o su cuenta GL cambió durante la conciliación; no se puede cerrar con el snapshot actual.'
      end
    end

    def exigir_abierta!(conciliacion)
      raise ErrorOperacion, 'La operación solo está disponible para conciliaciones abiertas.' unless conciliacion.estado == 'abierta'
    end

    def movimientos_gl(cuenta_contable_id, desde, hasta)
      ::DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuenta_contable_id)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: desde..hasta })
    end

    def saldo_libro(cuenta_contable_id, hasta)
      relation = ::DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuenta_contable_id)
        .where('cabezas_asientos_contables.estado = TRUE AND cabezas_asientos_contables.is_validated = TRUE AND cabezas_asientos_contables.fecha_equivalente <= ?', hasta)
      relation.sum(SIGNED_AMOUNT_SQL).to_d
    end

    def monto_firmado(detalle)
      (detalle.valor_debito || 0).to_d - (detalle.valor_credito || 0).to_d
    end

    def iguales?(a, b)
      a.to_d.round(6) == b.to_d.round(6)
    end

    def fecha!(value, campo)
      Date.parse(value.to_s)
    rescue ArgumentError, TypeError, Date::Error
      raise ErrorOperacion, "El campo #{campo} debe ser una fecha válida."
    end

    def decimal!(value, campo)
      number = BigDecimal(value.to_s)
      raise ErrorOperacion, "El campo #{campo} debe ser un importe decimal finito." unless number.finite?
      number = number.round(6, BigDecimal::ROUND_HALF_UP)
      raise ErrorOperacion, "El campo #{campo} excede el máximo permitido." if number.abs > MAX_VALOR_DECIMAL
      number
    rescue ArgumentError, TypeError
      raise ErrorOperacion, "El campo #{campo} debe ser un importe decimal válido."
    end

    def serializar(conciliacion)
      resultado = conciliacion.estado == 'cancelada' ? nil : resultado_actual(conciliacion)
      {
        id: conciliacion.id,
        estado: conciliacion.estado,
        cuenta_bancaria: { id: conciliacion.cuenta_bancaria_id, descripcion: conciliacion.cuenta_bancaria_descripcion_snapshot,
          numero_cuenta: conciliacion.numero_cuenta_snapshot, cuenta_contable_id: conciliacion.cuenta_contable_id,
          codigo: conciliacion.cuenta_contable_codigo_snapshot, descripcion_contable: conciliacion.cuenta_contable_descripcion_snapshot },
        divisa: { id: conciliacion.divisa_id, code: conciliacion.divisa_codigo_snapshot },
        periodo_fiscal: { id: conciliacion.periodo_fiscal_id, fecha_inicio: conciliacion.periodo_fecha_inicio_snapshot,
          fecha_cierre: conciliacion.periodo_fecha_cierre_snapshot },
        fecha_desde: conciliacion.fecha_desde, fecha_hasta: conciliacion.fecha_hasta,
        saldo_inicial_extracto: decimal_string(conciliacion.saldo_inicial_extracto),
        saldo_final_extracto: decimal_string(conciliacion.saldo_final_extracto),
        cancelacion: conciliacion.estado == 'cancelada' ? {
          motivo: conciliacion.motivo_cancelacion, usuario_id: conciliacion.usuario_cancelador_id,
          cancelada_at: conciliacion.cancelada_at
        } : nil,
        resultado_cierre: resultado,
        partidas: conciliacion.partidas_extractos_bancarios.map { |partida| serializar_partida(partida) },
        usuario_creador_id: conciliacion.usuario_creador_id, usuario_cerrador_id: conciliacion.usuario_cerrador_id,
        cerrada_at: conciliacion.cerrada_at
      }
    end

    def serializar_partida(partida)
      historial_matches = partida.conciliaciones_bancarias_matches.to_a.sort_by { |item| [item.created_at || Time.at(0), item.id || 0] }
      match = historial_matches.find(&:activo?)
      {
        id: partida.id, fecha: partida.fecha, referencia: partida.referencia, descripcion: partida.descripcion,
        monto: decimal_string(partida.monto), usuario_creador_id: partida.usuario_creador_id,
        match: match && serializar_match(match),
        historial_matches: historial_matches.map { |item| serializar_match(item) }
      }
    end

    def resultado_actual(conciliacion)
      partidas = conciliacion.partidas_extractos_bancarios.to_a
      saldo_extracto_calculado = conciliacion.saldo_inicial_extracto.to_d + partidas.sum { |partida| partida.monto.to_d }
      diferencia_extracto = saldo_extracto_calculado - conciliacion.saldo_final_extracto.to_d
      matches = ::ConciliacionBancariaMatch.activos.joins(:partida_extracto_bancario)
        .where(partidas_extractos_bancarios: { conciliacion_bancaria_id: conciliacion.id })
      pendientes_extracto = partidas.count do |partida|
        !partida.conciliaciones_bancarias_matches.any?(&:activo?)
      end

      if conciliacion.estado == 'cerrada'
        saldo_libro_inicial = conciliacion.saldo_libro_inicial.to_d
        saldo_libro_final = conciliacion.saldo_libro_final.to_d
        transito = conciliacion.movimientos_gl_transito.to_d
        saldo_banco_ajustado = conciliacion.saldo_banco_ajustado.to_d
        diferencia = conciliacion.diferencia_cierre.to_d
      else
        saldo_libro_inicial = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_desde - 1)
        saldo_libro_final = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_hasta)
        detalle_ids = matches.select(:detalle_asiento_contable_id)
        transito = movimientos_gl(conciliacion.cuenta_contable_id, conciliacion.fecha_desde, conciliacion.fecha_hasta)
          .where.not(detalles_asientos_contables: { id: detalle_ids }).sum(SIGNED_AMOUNT_SQL).to_d
        saldo_banco_ajustado = conciliacion.saldo_final_extracto.to_d + transito
        diferencia = saldo_banco_ajustado - saldo_libro_final
      end

      {
        saldo_libro_inicial: decimal_string(saldo_libro_inicial),
        saldo_libro_apertura_snapshot: decimal_string(conciliacion.saldo_libro_apertura_snapshot),
        diferencia_saldo_apertura: decimal_string(saldo_libro_inicial - conciliacion.saldo_libro_apertura_snapshot.to_d),
        saldo_libro_final: decimal_string(saldo_libro_final),
        movimientos_gl_transito: decimal_string(transito),
        saldo_banco_ajustado: decimal_string(saldo_banco_ajustado),
        diferencia: decimal_string(diferencia),
        saldo_extracto_calculado: decimal_string(saldo_extracto_calculado),
        diferencia_movimientos_extracto: decimal_string(diferencia_extracto),
        partidas_extracto_pendientes: pendientes_extracto,
        cuadra: iguales?(diferencia, 0) && iguales?(diferencia_extracto, 0) &&
          iguales?(saldo_libro_inicial, conciliacion.saldo_libro_apertura_snapshot) && pendientes_extracto.zero?,
        cerrado: conciliacion.estado == 'cerrada'
      }
    end

    def serializar_match(match)
      detalle = match.detalle_asiento_contable
      cabeza = detalle.cabeza_asiento_contable
      { id: match.id, detalle_asiento_contable_id: detalle.id, cabeza_asiento_contable_id: cabeza.id,
        codigo_asiento: match.codigo_asiento_snapshot, fecha_libro: match.fecha_libro_snapshot,
        referencia_extracto: match.referencia_snapshot, fecha_extracto: match.fecha_extracto_snapshot,
        creado_at: match.created_at,
        monto: decimal_string(match.monto_snapshot), usuario_id: match.usuario_id,
        usuario_desvinculador_id: match.usuario_desvinculador_id,
        activo: match.activo?, desvinculado_at: match.desvinculado_at }
    end

    def decimal_string(value)
      value.to_d.round(6).to_s('F')
    end
  end
end
