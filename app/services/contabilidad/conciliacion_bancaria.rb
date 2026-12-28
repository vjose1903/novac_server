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
          evidencia = detalle.evidencia_moneda_detalle_asiento
          next if conciliacion.configuracion_moneda_extranjera_id.present? && !evidencia_conciliable_fx?(conciliacion, evidencia, cabeza.fecha_equivalente)
          next if conciliacion.configuracion_moneda_extranjera_id.blank? && evidencia&.es_moneda_funcional_snapshot == false

          { id: detalle.id, cabeza_asiento_contable_id: cabeza.id, codigo_asiento: cabeza.codigo,
            fecha: cabeza.fecha_equivalente, comentario: cabeza.comentario,
            debito: decimal_string(detalle.valor_debito || 0), credito: decimal_string(detalle.valor_credito || 0),
            monto_firmado: decimal_string(monto_firmado(detalle)),
            monto_divisa: evidencia&.importe_divisa && decimal_string(evidencia.importe_divisa),
            monto_divisa_firmado: evidencia && decimal_string(evidencia.importe_divisa.to_d * (detalle.valor_debito.present? ? 1 : -1)),
            divisa: evidencia && { id: evidencia.divisa_id, code: evidencia.divisa_codigo_snapshot },
            tasa_snapshot: evidencia&.tasa_aplicada && decimal_rate_string(evidencia.tasa_aplicada) }
        end.compact
    end

    def crear!(atributos:, actor:)
      ::ConciliacionBancaria.transaction do
        cuenta_bancaria = ::CuentaBancaria.lock.includes(:divisa, :cuenta_contable).find(atributos.fetch(:cuenta_bancaria_id))
        fecha_desde = fecha!(atributos.fetch(:fecha_desde), 'fecha_desde')
        fecha_hasta = fecha!(atributos.fetch(:fecha_hasta), 'fecha_hasta')
        saldo_inicial = decimal!(atributos.fetch(:saldo_inicial_extracto), 'saldo_inicial_extracto')
        saldo_final = decimal!(atributos.fetch(:saldo_final_extracto), 'saldo_final_extracto')
        validar_rango!(fecha_desde, fecha_hasta)
        if cuenta_bancaria.divisa&.is_principal
          validar_cuenta_funcional!(cuenta_bancaria)
        else
          next crear_fx!(cuenta_bancaria, fecha_desde, fecha_hasta, saldo_inicial, saldo_final, atributos, actor)
        end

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
        arrastre = anterior ? anterior.movimientos_gl_transito.to_d : 0
        if anterior && anterior.configuracion_moneda_extranjera_id.nil?
          raise ErrorOperacion, 'El cierre anterior no conserva evidencia de cobertura de tránsitos; requiere revisión contable.' unless
            anterior.cobertura_transitos_snapshot.is_a?(Hash) && anterior.cobertura_transitos_snapshot['version'] == 1
          pendientes = TransitosBancarios.new.arrastrados(Struct.new(:cuenta_contable_id, :fecha_desde).new(cuenta_bancaria.cuenta_contable_id, fecha_desde))
          registros = pendientes.includes(detalle_asiento_contable: :cabeza_asiento_contable).to_a
          raise ErrorOperacion, 'El cierre anterior contiene tránsitos sin detalle histórico verificable; requiere revisión contable.' unless
            TransitosBancarios.new.cobertura(registros) == anterior.cobertura_transitos_snapshot &&
            registros.all? { |t| TransitosBancarios.new.vigente?(t) } && iguales?(registros.sum(&:monto_snapshot), arrastre)
        end
        raise ErrorOperacion, 'El saldo inicial ajustado del extracto no coincide con el saldo GL validado.' unless iguales?(saldo_inicial + arrastre, saldo_libro_inicio)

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
      emparejar_grupo!(conciliacion_id: conciliacion_id, partida_id: partida_id, detalle_ids: [detalle_id], actor: actor).first
    end

    def emparejar_grupo!(conciliacion_id:, partida_id:, detalle_ids:, actor:)
      ids = Array(detalle_ids).map { |id| Integer(id.to_s, 10) }
      raise ErrorOperacion, 'Seleccione entre 1 y 100 líneas distintas.' unless ids.size.between?(1, 100) && ids.uniq == ids && ids.all?(&:positive?)
      ::ConciliacionBancaria.transaction do
        conciliacion = ::ConciliacionBancaria.lock.find(conciliacion_id)
        exigir_abierta!(conciliacion)
        partida = conciliacion.partidas_extractos_bancarios.lock.find(partida_id)
        raise ErrorOperacion, 'La partida del extracto ya tiene un match activo.' if partida.conciliaciones_bancarias_matches.activos.exists?
        detalles = ::DetalleAsientoContable.where(id: ids).order(:id).lock.to_a
        raise ErrorOperacion, 'Alguna línea GL no existe.' unless detalles.size == ids.size
        importes = detalles.map do |detalle|
          validar_detalle_emparejable!(conciliacion, partida, detalle, detalle.cabeza_asiento_contable, comparar_importe: false)
          importe_partida_gl(conciliacion, detalle)
        end
        raise ErrorOperacion, 'La suma firmada de las líneas GL no coincide con el extracto.' unless iguales?(importes.sum, partida.monto)
        detalles.map do |detalle|
          cabeza = detalle.cabeza_asiento_contable
          match = ::ConciliacionBancariaMatch.create!(
          partida_extracto_bancario: partida,
          detalle_asiento_contable: detalle,
          usuario: actor,
          monto_snapshot: monto_firmado(detalle),
          fecha_extracto_snapshot: partida.fecha,
          fecha_libro_snapshot: cabeza.fecha_equivalente,
          referencia_snapshot: partida.referencia,
          codigo_asiento_snapshot: cabeza.codigo.to_s,
          divisa_id_snapshot: detalle.evidencia_moneda_detalle_asiento&.divisa_id,
          divisa_codigo_snapshot: detalle.evidencia_moneda_detalle_asiento&.divisa_codigo_snapshot,
          monto_divisa_snapshot: detalle.evidencia_moneda_detalle_asiento&.importe_divisa,
          tasa_snapshot: detalle.evidencia_moneda_detalle_asiento&.tasa_aplicada
          )
          serializar_match(match)
        end
      end
    rescue ArgumentError, TypeError
      raise ErrorOperacion, 'Identificadores de líneas inválidos.'
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    def desvincular!(conciliacion_id:, partida_id:, actor:)
      ::ConciliacionBancaria.transaction do
        conciliacion = ::ConciliacionBancaria.lock.find(conciliacion_id)
        exigir_abierta!(conciliacion)
        partida = conciliacion.partidas_extractos_bancarios.lock.find(partida_id)
        raise ErrorOperacion, 'La identificación del cargo conserva su vínculo; cancele la conciliación si requiere corregirlo.' if partida.identificacion_cargo_bancario
        matches = partida.conciliaciones_bancarias_matches.activos.order(:id).lock.to_a
        raise ErrorOperacion, 'La partida no tiene un match activo.' if matches.empty?
        momento = Time.current
        matches.each { |match| match.update!(desvinculado_at: momento, usuario_desvinculador: actor) }
        serializados = matches.map { |match| serializar_match(match) }
        serializados.size == 1 ? serializados.first : serializados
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

    def cerrar!(id:, actor:, tasa_cierre: nil)
      ::ConciliacionBancaria.transaction do
        conciliacion_previa = ::ConciliacionBancaria.find(id)
        banco = ::CuentaBancaria.lock.find(conciliacion_previa.cuenta_bancaria_id)
        conciliacion = ::ConciliacionBancaria.lock.find(id)
        unless conciliacion.cuenta_bancaria_id == banco.id
          raise ErrorOperacion, 'La cuenta bancaria asociada cambió mientras se bloqueaba la conciliación.'
        end
        exigir_abierta!(conciliacion)
        if conciliacion.configuracion_moneda_extranjera_id.present?
          next cerrar_fx!(conciliacion: conciliacion, banco: banco, actor: actor, tasa_cierre: tasa_cierre)
        end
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
          matches = partida.conciliaciones_bancarias_matches.select(&:activo?)
          detalles = matches.map(&:detalle_asiento_contable)
          unless detalles.any? && detalles.all? { |d| detalle_vigente?(conciliacion, d, d&.cabeza_asiento_contable) } &&
              matches.all? { |m| snapshot_match_vigente?(m) } &&
              iguales?(detalles.sum { |d| monto_firmado(d) }, partida.monto)
            raise ErrorOperacion, "El match de la partida #{partida.referencia} cambió o dejó de estar validado; revise la línea GL antes del cierre."
          end
        end

        total_extracto = conciliacion.saldo_inicial_extracto.to_d + partidas.sum { |partida| partida.monto.to_d }
        raise ErrorOperacion, 'El saldo final no coincide con el saldo inicial más los movimientos del extracto.' unless iguales?(total_extracto, conciliacion.saldo_final_extracto)

        libro_inicio = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_desde - 1)
        anteriores = TransitosBancarios.new.arrastrados(conciliacion).includes(detalle_asiento_contable: :cabeza_asiento_contable).to_a
        raise ErrorOperacion, 'Un tránsito histórico cambió.' unless anteriores.all? { |t| TransitosBancarios.new.vigente?(t) }
        arrastre = anteriores.sum { |t| t.monto_snapshot }
        raise ErrorOperacion, 'El saldo inicial ajustado no coincide con el mayor.' unless iguales?(libro_inicio, conciliacion.saldo_inicial_extracto.to_d + arrastre)
        raise ErrorOperacion, 'El saldo GL de apertura cambió desde que se abrió la conciliación.' unless iguales?(libro_inicio, conciliacion.saldo_libro_apertura_snapshot)
        libro_final = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_hasta)
        matches_activos = ::ConciliacionBancariaMatch.activos
          .joins(:partida_extracto_bancario)
          .where(partidas_extractos_bancarios: { conciliacion_bancaria_id: conciliacion.id })
        detalle_ids = matches_activos.select(:detalle_asiento_contable_id)
        movimientos_libro = movimientos_gl(conciliacion.cuenta_contable_id, conciliacion.fecha_desde, conciliacion.fecha_hasta)
        pendientes_gl = movimientos_libro.where.not(detalles_asientos_contables: { id: detalle_ids }).to_a
        clasificados = ::TransitoBancario.where(conciliacion_bancaria_id: conciliacion.id)
          .where.not(detalle_asiento_contable_id: detalle_ids).includes(detalle_asiento_contable: :cabeza_asiento_contable).to_a
        unless pendientes_gl.map(&:id).sort == clasificados.map(&:detalle_asiento_contable_id).sort && clasificados.all? { |t| TransitosBancarios.new.vigente?(t) }
          raise ErrorOperacion, 'Clasifique explícitamente cada movimiento GL pendiente antes de cerrar.'
        end
        ids_emparejados = matches_activos.pluck(:detalle_asiento_contable_id)
        transito = anteriores.reject { |t| ids_emparejados.include?(t.detalle_asiento_contable_id) }.sum { |t| t.monto_snapshot } +
          clasificados.sum { |t| t.monto_snapshot }
        saldo_banco_ajustado = conciliacion.saldo_final_extracto.to_d + transito
        diferencia = saldo_banco_ajustado - libro_final
        raise ErrorOperacion, "La conciliación no cuadra. Diferencia entre banco ajustado y saldo libro: #{diferencia.to_s('F')}. No se generó ningún ajuste." unless iguales?(saldo_banco_ajustado, libro_final)

        conciliacion.update!(
          estado: 'cerrada', usuario_cerrador: actor, cerrada_at: Time.current,
          saldo_libro_inicial: libro_inicio, saldo_libro_final: libro_final,
          movimientos_gl_transito: transito, saldo_banco_ajustado: saldo_banco_ajustado,
          diferencia_cierre: diferencia,
          cobertura_transitos_snapshot: TransitosBancarios.new.cobertura(
            anteriores.reject { |t| ids_emparejados.include?(t.detalle_asiento_contable_id) } + clasificados
          )
        )
        serializar(conciliacion.reload)
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    private

    def crear_fx!(banco, desde, hasta, saldo_inicial, saldo_final, atributos, actor)
      validar_cuenta_fx!(banco)
      politica, configuracion = politica_fx_vigente!(desde, hasta)
      tasa_apertura, tasa_id_apertura = tasa_fx!(banco.divisa, desde, politica.fuente_tasa, atributos[:tasa_apertura], 'apertura')
      saldo_inicial_funcional = (saldo_inicial * tasa_apertura).round(6, BigDecimal::ROUND_HALF_UP)
      existentes = ::ConciliacionBancaria.where(cuenta_bancaria_id: banco.id).where.not(estado: 'cancelada')
        .order(fecha_hasta: :desc).lock.to_a
      raise ErrorOperacion, 'La cuenta bancaria ya tiene una conciliación abierta.' if existentes.any? { |item| item.estado == 'abierta' }
      raise ErrorOperacion, 'El rango se solapa con una conciliación existente.' if existentes.any? { |item| item.fecha_desde <= hasta && item.fecha_hasta >= desde }

      anterior = existentes.select { |item| item.estado == 'cerrada' }.max_by(&:fecha_hasta)
      if anterior
        raise ErrorOperacion, 'El siguiente rango debe iniciar el día posterior a la última conciliación cerrada.' unless desde == anterior.fecha_hasta + 1
        raise ErrorOperacion, 'El saldo inicial debe coincidir con el saldo final en divisa de la conciliación anterior.' unless iguales?(saldo_inicial, anterior.saldo_final_extracto)
      end
      periodo = validar_periodo_abierto!(desde, hasta)
      lock_error = ConciliacionBancariaLock.lock_and_check_closed!(cuenta_ids: [banco.cuenta_contable_id], fechas: [desde, hasta])
      raise ErrorOperacion, lock_error if lock_error
      saldo_libro_inicio = saldo_libro(banco.cuenta_contable_id, desde - 1)
      arrastre = BigDecimal('0')
      if anterior
        raise ErrorOperacion, 'La conciliación anterior no conserva la cobertura FX; requiere revisión contable.' unless
          anterior.configuracion_moneda_extranjera_id.present? && anterior.divisa_id == banco.divisa_id &&
          anterior.cobertura_transitos_snapshot.is_a?(Hash) && anterior.cobertura_transitos_snapshot['version'] == 2
        registros = TransitosBancarios.new.arrastrados(Struct.new(:cuenta_contable_id, :fecha_desde).new(banco.cuenta_contable_id, desde)).to_a
        unless TransitosBancarios.new.cobertura(registros, fx: true) == anterior.cobertura_transitos_snapshot &&
            registros.all? { |t| t.divisa_id_snapshot == banco.divisa_id && TransitosBancarios.new.vigente?(t) }
          raise ErrorOperacion, 'El arrastre FX no conserva evidencia histórica verificable.'
        end
        arrastre = registros.sum(&:monto_snapshot)
      end
      if politica.tratamiento_apertura == 'conservar_libro'
        raise ErrorOperacion, 'La apertura en divisa convertida no coincide con el saldo GL funcional de apertura.' unless iguales?(saldo_inicial_funcional + arrastre, saldo_libro_inicio)
      end

      conciliacion = ::ConciliacionBancaria.create!(
        cuenta_bancaria: banco, divisa: banco.divisa, cuenta_contable: banco.cuenta_contable, periodo_fiscal: periodo,
        usuario_creador: actor, fecha_desde: desde, fecha_hasta: hasta,
        saldo_inicial_extracto: saldo_inicial, saldo_final_extracto: saldo_final,
        saldo_libro_apertura_snapshot: saldo_libro_inicio, estado: 'abierta',
        cuenta_bancaria_descripcion_snapshot: banco.descripcion.to_s, numero_cuenta_snapshot: banco.numero_cuenta.to_s,
        divisa_codigo_snapshot: codigo_divisa(banco.divisa), cuenta_contable_codigo_snapshot: banco.cuenta_contable.codigo.to_s,
        cuenta_contable_descripcion_snapshot: banco.cuenta_contable.descripcion.to_s,
        periodo_fecha_inicio_snapshot: periodo.fecha_inicio, periodo_fecha_cierre_snapshot: periodo.fecha_cierre,
        configuracion_moneda_extranjera: configuracion, fuente_tasa_snapshot: politica.fuente_tasa,
        tasa_apertura_snapshot: tasa_apertura, fecha_tasa_apertura: desde, tasa_cambio_apertura_id: tasa_id_apertura,
        saldo_inicial_funcional_snapshot: saldo_inicial_funcional
      )
      diferencia_apertura = saldo_inicial_funcional + arrastre - saldo_libro_inicio
      if iguales?(diferencia_apertura, 0)
        raise ErrorOperacion, 'La política de apertura guardada no es válida.' unless politica.tratamiento_apertura.in?(%w[conservar_libro revaluar_apertura])
      elsif politica.tratamiento_apertura == 'revaluar_apertura'
        asiento = generar_ajuste_revaluacion_fx!(conciliacion, banco, politica, diferencia_apertura, actor, fecha: desde, revision: 1)
        conciliacion.update!(asiento_revaluacion_apertura: asiento)
      else
        raise ErrorOperacion, 'La apertura en divisa convertida no coincide con el saldo GL funcional de apertura.'
      end
      serializar(conciliacion.reload)
    end

    def cerrar_fx!(conciliacion:, banco:, actor:, tasa_cierre:)
      validar_cuenta_fx!(banco, conciliacion: conciliacion)
      validar_snapshot_cuenta!(conciliacion, banco)
      configuracion = conciliacion.configuracion_moneda_extranjera
      unless configuracion&.publicada_at.present? && configuracion.id.to_s == conciliacion.configuracion_moneda_extranjera_id.to_s
        raise ErrorOperacion, 'La conciliación perdió el snapshot de su configuración FX publicada.'
      end
      politica = configuracion.politicas_monedas_extranjeras.lock.find_by(evento_key: 'conciliacion_bancaria_fx')
      unless politica&.valid? && politica.fuente_tasa == conciliacion.fuente_tasa_snapshot
        raise ErrorOperacion, 'La política FX guardada en la apertura ya no es válida.'
      end
      periodo = validar_periodo_abierto!(conciliacion.fecha_desde, conciliacion.fecha_hasta)
      unless periodo.id == conciliacion.periodo_fiscal_id && periodo.fecha_inicio == conciliacion.periodo_fecha_inicio_snapshot &&
          periodo.fecha_cierre == conciliacion.periodo_fecha_cierre_snapshot
        raise ErrorOperacion, 'El período fiscal asociado a la conciliación cambió desde su apertura.'
      end
      lock_error = ConciliacionBancariaLock.lock_and_check_closed!(cuenta_ids: [conciliacion.cuenta_contable_id], fechas: [conciliacion.fecha_desde, conciliacion.fecha_hasta])
      raise ErrorOperacion, lock_error if lock_error
      movimientos_periodo = movimientos_gl(conciliacion.cuenta_contable_id, conciliacion.fecha_desde, conciliacion.fecha_hasta)
        .where('cabezas_asientos_contables.periodo_fiscal_id IS DISTINCT FROM ?', conciliacion.periodo_fiscal_id)
      raise ErrorOperacion, 'Hay líneas GL FX del intervalo asociadas a otro período fiscal; corríjalas antes del cierre.' if movimientos_periodo.exists?
      partidas = conciliacion.partidas_extractos_bancarios.includes(:conciliaciones_bancarias_matches).lock.to_a
      partidas.each do |partida|
        matches = partida.conciliaciones_bancarias_matches.select(&:activo?)
        raise ErrorOperacion, "No se puede cerrar: la partida #{partida.referencia} no tiene match activo." if matches.empty?
        suma = matches.sum do |match|
          detalle = match.detalle_asiento_contable
          validar_detalle_emparejable!(conciliacion, partida, detalle, detalle&.cabeza_asiento_contable, comparar_importe: false, existente: true)
          raise ErrorOperacion, "El snapshot GL de #{partida.referencia} cambió." unless snapshot_match_vigente?(match)
          evidencia = detalle.evidencia_moneda_detalle_asiento
          unless match.divisa_id_snapshot.to_s == evidencia.divisa_id.to_s &&
              match.divisa_codigo_snapshot.to_s == evidencia.divisa_codigo_snapshot.to_s &&
              iguales?(match.monto_divisa_snapshot, evidencia.importe_divisa) &&
              iguales?(match.tasa_snapshot, evidencia.tasa_aplicada)
            raise ErrorOperacion, "El snapshot FX de la partida #{partida.referencia} cambió después del match."
          end
          importe_partida_gl(conciliacion, detalle)
        end
        raise ErrorOperacion, "El total FX de #{partida.referencia} cambió." unless iguales?(suma, partida.monto)
      end
      total_extracto = conciliacion.saldo_inicial_extracto.to_d + partidas.sum { |partida| partida.monto.to_d }
      raise ErrorOperacion, 'El saldo final en divisa no coincide con el saldo inicial más los movimientos del extracto.' unless iguales?(total_extracto, conciliacion.saldo_final_extracto)

      libro_inicio = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_desde - 1)
      raise ErrorOperacion, 'El saldo GL funcional de apertura cambió desde que se abrió la conciliación.' unless iguales?(libro_inicio, conciliacion.saldo_libro_apertura_snapshot)
      anteriores = TransitosBancarios.new.arrastrados(conciliacion).to_a
      previa = ::ConciliacionBancaria.where(cuenta_bancaria_id: conciliacion.cuenta_bancaria_id, estado: 'cerrada')
        .where('fecha_hasta < ?', conciliacion.fecha_desde).order(fecha_hasta: :desc).first
      if previa && (previa.configuracion_moneda_extranjera_id.blank? ||
          TransitosBancarios.new.cobertura(anteriores, fx: true) != previa.cobertura_transitos_snapshot)
        raise ErrorOperacion, 'La cobertura de tránsitos FX anterior cambió; requiere revisión contable.'
      end
      validar_transitos_fx!(conciliacion, anteriores)
      arrastre_inicial = anteriores.sum(&:monto_snapshot)
      libro_esperado_apertura = conciliacion.saldo_libro_apertura_snapshot.to_d + impacto_asiento_banco(conciliacion.asiento_revaluacion_apertura, conciliacion.cuenta_contable_id)
      raise ErrorOperacion, 'El snapshot funcional inicial no coincide con el valor convertido y los tránsitos históricos.' unless
        iguales?(libro_esperado_apertura, conciliacion.saldo_inicial_funcional_snapshot.to_d + arrastre_inicial)
      tasa, tasa_id = tasa_fx!(banco.divisa, conciliacion.fecha_hasta, politica.fuente_tasa, tasa_cierre, 'cierre')
      saldo_final_funcional = (conciliacion.saldo_final_extracto.to_d * tasa).round(6, BigDecimal::ROUND_HALF_UP)
      libro_final = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_hasta)
      matches_activos = ::ConciliacionBancariaMatch.activos.joins(:partida_extracto_bancario)
        .where(partidas_extractos_bancarios: { conciliacion_bancaria_id: conciliacion.id })
      detalle_ids = matches_activos.select(:detalle_asiento_contable_id)
      movimientos = movimientos_gl(conciliacion.cuenta_contable_id, conciliacion.fecha_desde, conciliacion.fecha_hasta)
      pendientes = transito_sin_revaluaciones(movimientos.where.not(detalles_asientos_contables: { id: detalle_ids }), conciliacion).to_a
      clasificados = ::TransitoBancario.where(conciliacion_bancaria_id: conciliacion.id)
        .where.not(detalle_asiento_contable_id: detalle_ids).to_a
      validar_transitos_fx!(conciliacion, clasificados)
      unless pendientes.map(&:id).sort == clasificados.map(&:detalle_asiento_contable_id).sort
        raise ErrorOperacion, 'Clasifique explícitamente cada movimiento FX pendiente antes de cerrar.'
      end
      ids_emparejados = matches_activos.pluck(:detalle_asiento_contable_id)
      cobertura = anteriores.reject { |t| ids_emparejados.include?(t.detalle_asiento_contable_id) } + clasificados
      transito = cobertura.sum(&:monto_snapshot)
      saldo_banco_ajustado = saldo_final_funcional + transito
      diferencia = saldo_banco_ajustado - libro_final
      if !iguales?(diferencia, 0)
        if politica.tratamiento_cierre == 'bloquear_diferencia'
          raise ErrorOperacion, "La conciliación FX no cuadra (diferencia funcional #{diferencia.to_s('F')}); la política configurada bloquea el cierre."
        end
        asiento_revaluacion = generar_ajuste_revaluacion_fx!(conciliacion, banco, politica, diferencia, actor,
          fecha: conciliacion.fecha_hasta, revision: 2)
        conciliacion.asiento_revaluacion_cierre = asiento_revaluacion
        asiento_reversa = if politica.politica_reversa == 'primer_dia_siguiente_periodo'
          generar_reversa_revaluacion_fx!(conciliacion, banco, politica, diferencia, asiento_revaluacion, actor)
        end
        conciliacion.asiento_reversa_revaluacion = asiento_reversa if asiento_reversa
        libro_final = saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_hasta)
        transito = cobertura.sum(&:monto_snapshot)
        saldo_banco_ajustado = saldo_final_funcional + transito
        diferencia = saldo_banco_ajustado - libro_final
        raise ErrorOperacion, 'El asiento de revaluación no cuadró la conciliación; se revirtió la transacción y no se cerró.' unless iguales?(diferencia, 0)
      end

      conciliacion.update!(
        estado: 'cerrada', usuario_cerrador: actor, cerrada_at: Time.current,
        saldo_libro_inicial: libro_inicio, saldo_libro_final: libro_final,
        movimientos_gl_transito: transito, saldo_banco_ajustado: saldo_banco_ajustado,
        diferencia_cierre: diferencia, tasa_cierre_snapshot: tasa, fecha_tasa_cierre: conciliacion.fecha_hasta,
        tasa_cambio_cierre_id: tasa_id, saldo_final_funcional_snapshot: saldo_final_funcional,
        cobertura_transitos_snapshot: TransitosBancarios.new.cobertura(cobertura, fx: true)
      )
      serializar(conciliacion.reload)
    end

    def validar_cuenta_fx!(banco, conciliacion: nil)
      raise ErrorOperacion, 'La cuenta bancaria no está activa.' unless banco.estado?
      if conciliacion
        historica = conciliacion.configuracion_moneda_extranjera_id.present? &&
          conciliacion.divisa_id == banco.divisa_id && conciliacion.cuenta_contable_id == banco.cuenta_contable_id &&
          conciliacion.divisa_codigo_snapshot.present? && conciliacion.divisa_codigo_snapshot == codigo_divisa(banco.divisa) &&
          conciliacion.fecha_tasa_apertura == conciliacion.fecha_desde &&
          conciliacion.tasa_apertura_snapshot.present? && conciliacion.tasa_apertura_snapshot.to_d.positive?
        raise ErrorOperacion, 'La conciliación FX no conserva la identidad y tasa históricas de apertura.' unless historica
      else
        raise ErrorOperacion, 'La conciliación FX requiere una divisa extranjera activa.' unless banco.divisa&.estado? && !banco.divisa.is_principal
      end
      raise ErrorOperacion, 'La cuenta bancaria debe tener una cuenta GL auxiliar activa.' unless banco.cuenta_contable&.estado? && !banco.cuenta_contable.is_control
      raise ErrorOperacion, 'La cuenta bancaria no tiene cuenta GL asociada.' if banco.cuenta_contable_id.blank?
    end

    def politica_fx_vigente!(desde, hasta)
      Contabilidad::AdvisoryLock.acquire!(::Contabilidad::ConfiguracionMonedaExtranjera::LOCK_KEY)
      configuracion = ::ConfiguracionMonedaExtranjera.where.not(publicada_at: nil)
        .where('vigente_desde <= ?', desde).order(vigente_desde: :desc, version: :desc).lock.first
      raise ErrorOperacion, 'No hay una política FX publicada vigente para la fecha de apertura.' unless configuracion
      siguiente = ::ConfiguracionMonedaExtranjera.where.not(publicada_at: nil)
        .where('vigente_desde > ?', desde).order(vigente_desde: :asc, version: :asc).lock.first
      if siguiente && siguiente.vigente_desde <= hasta
        raise ErrorOperacion, 'El rango cruza una nueva vigencia de política FX. Divida la conciliación para que una sola versión cubra apertura y cierre.'
      end
      politica = configuracion.politicas_monedas_extranjeras.lock.find_by(evento_key: 'conciliacion_bancaria_fx')
      raise ErrorOperacion, 'La política de conciliación bancaria FX no está configurada.' unless politica&.valid?
      [politica, configuracion]
    end

    def tasa_fx!(divisa, fecha, fuente, tasa_manual, contexto)
      if fuente == 'captura_manual'
        raise ErrorOperacion, "Debe capturar la tasa de #{contexto} para #{fecha.iso8601}." if tasa_manual.blank?
        tasa = decimal_tasa!(tasa_manual, "tasa_#{contexto}")
        raise ErrorOperacion, 'La tasa de cambio debe ser mayor que cero.' unless tasa.positive?
        return [tasa, nil]
      end
      tasas = ::TasaCambio.where(divisa_id: divisa.id, fecha_equivalente: fecha).order(:id).lock.limit(2).to_a
      raise ErrorOperacion, "Se requiere exactamente una tasa registrada para #{divisa.nombre} el #{fecha.iso8601}." unless tasas.one? && tasas.first.valor.to_d.positive?
      [tasas.first.valor.to_d.round(10, BigDecimal::ROUND_HALF_UP), tasas.first.id]
    end

    def generar_ajuste_revaluacion_fx!(conciliacion, banco, politica, diferencia, actor, fecha:, revision:)
      plantilla = ::PlantillaAsientoAutomatico.vigente('revaluacion_bancaria_fx', fecha).lock.first
      raise ErrorOperacion, 'No hay plantilla de revaluación bancaria FX publicada y vigente; no se generó ningún asiento.' unless plantilla
      plantilla.validar_completa!
      importes_revaluacion = importes_revaluacion_fx(diferencia)
      propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
        plantilla: plantilla, fecha: fecha, evento_key: 'revaluacion_bancaria_fx',
        origen_type: 'ConciliacionBancaria', origen_id: conciliacion.id, revision: revision,
        importes: importes_revaluacion,
        contexto: { conciliacion_bancaria: conciliacion, cuenta_bancaria: banco,
          politica_moneda_extranjera: politica }
      )
      Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
        propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "Revaluación FX de conciliación bancaria ##{conciliacion.id}"
      )
    rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
        Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
        Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
        Contabilidad::AsientosAutomaticos::ErrorPersistencia => error
      raise ErrorOperacion, "No se pudo generar el ajuste de revaluación FX: #{error.message}"
    end

    def generar_reversa_revaluacion_fx!(conciliacion, banco, politica, _diferencia, asiento_original, actor)
      fecha = (conciliacion.fecha_hasta + 1.month).beginning_of_month
      PeriodoFiscal.with_open_period_for!(fecha)
      evento_original = ::ContabilizacionAutomatica.lock.find_by!(
        evento_key: 'revaluacion_bancaria_fx', origen_type: 'ConciliacionBancaria',
        origen_id: conciliacion.id, revision: 2, estado: 'procesada',
        cabeza_asiento_contable_id: asiento_original.id
      )
      unless evento_original.procesada_historicamente? && asiento_original.estado? && asiento_original.is_validated?
        raise ErrorOperacion, 'El ajuste de cierre FX original no está procesado y validado para revertir.'
      end
      plantilla_original = ::PlantillaAsientoAutomatico.find_by(
        key: evento_original.plantilla_key, version: evento_original.plantilla_version
      )
      raise ErrorOperacion, 'No se encuentra la versión de plantilla usada por el ajuste FX original.' unless plantilla_original
      detalles_originales = asiento_original.detalles_asientos_contables.order(:id).to_a
      raise ErrorOperacion, 'El ajuste FX original no conserva líneas para generar una reversa exacta.' if detalles_originales.empty?
      lineas = detalles_originales.map.with_index do |detalle, indice|
        cuenta = ::CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id, estado: true, is_control: false)
        unless cuenta && cuenta.cuenta_control_id.to_s == detalle.cuenta_contable_control_id.to_s
          raise ErrorOperacion, 'Una cuenta o control histórico ya no está disponible para la reversa FX exacta.'
        end
        linea_reversa_fx(detalle, indice + 1, conciliacion.id)
      end
      identidad = { evento_key: 'revaluacion_bancaria_fx', origen_type: 'ConciliacionBancaria',
        origen_id: conciliacion.id, revision: 3 }
      propuesta = identidad.merge(
        plantilla_key: evento_original.plantilla_key,
        plantilla_version: evento_original.plantilla_version,
        fecha: fecha,
        total_debito: lineas.sum { |linea| BigDecimal((linea[:valor_debito] || 0).to_s) },
        total_credito: lineas.sum { |linea| BigDecimal((linea[:valor_credito] || 0).to_s) },
        lineas: lineas
      )
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
        propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "Reversa de revaluación FX de conciliación bancaria ##{conciliacion.id}"
      )
      validar_asiento_reverso_fx!(asiento_original, asiento)
      evento = ::ContabilizacionAutomatica.lock.find_by!(
        evento_key: 'revaluacion_bancaria_fx', origen_type: 'ConciliacionBancaria',
        origen_id: conciliacion.id, revision: 3, cabeza_asiento_contable_id: asiento.id, estado: 'procesada'
      )
      request_key = "conciliacion-bancaria-fx-reversa:#{conciliacion.id}"
      fingerprint = Digest::SHA256.hexdigest([conciliacion.id, asiento_original.id, fecha.iso8601,
        evento_original.plantilla_key, evento_original.plantilla_version, politica.id, actor.id].join(':'))
      ::ReversionConciliacionBancaria.create!(
        conciliacion_bancaria: conciliacion, user: actor, contabilizacion_automatica: evento,
        cabeza_asiento_contable: asiento, request_key: request_key, request_fingerprint: fingerprint,
        fecha_efectiva: fecha, motivo: 'Reversa automática según política cambiaria publicada.',
        plantilla_key: evento_original.plantilla_key, plantilla_version: evento_original.plantilla_version
      )
      asiento
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, "No se pudo registrar la reversa en el primer día del próximo período: #{error.message}"
    rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
        Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
        Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
        Contabilidad::AsientosAutomaticos::ErrorPersistencia => error
      raise ErrorOperacion, "No se pudo generar la reversa de revaluación FX: #{error.message}"
    end

    def validar_asiento_reverso_fx!(original, reverso)
      originales = original.detalles_asientos_contables.order(:id).to_a
      reversas = reverso.detalles_asientos_contables.order(:id).to_a
      valido = originales.length == reversas.length && originales.all? do |linea|
        candidatas = reversas.select do |otra|
          otra.rol_contable.to_s == linea.rol_contable.to_s &&
            otra.cuenta_contable_auxiliar_id.to_s == linea.cuenta_contable_auxiliar_id.to_s &&
            otra.cuenta_contable_control_id.to_s == linea.cuenta_contable_control_id.to_s &&
            otra.origen_type.to_s == linea.origen_type.to_s && otra.origen_id.to_s == linea.origen_id.to_s
        end
        candidatas.one? &&
          iguales?(candidatas.first.valor_debito || 0, linea.valor_credito || 0) &&
          iguales?(candidatas.first.valor_credito || 0, linea.valor_debito || 0)
      end
      raise ErrorOperacion, 'El asiento de reversa no invierte exactamente el asiento FX original.' unless valido
    end

    def linea_reversa_fx(detalle, orden, conciliacion_id)
      {
        orden: orden, concepto: "Reversa #{detalle.rol_contable}",
        cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
        cuenta_contable_control_id: detalle.cuenta_contable_control_id,
        valor_debito: detalle.valor_credito, valor_credito: detalle.valor_debito,
        cuenta_comun: detalle.cuenta_comun, forma_pago: detalle.forma_pago,
        rol_contable: detalle.rol_contable, tercero_type: detalle.tercero_type,
        tercero_id: detalle.tercero_id, entidad_type: detalle.entidad_type,
        entidad_id: detalle.entidad_id, origen_type: 'ConciliacionBancaria',
        origen_id: conciliacion_id, origen_detalle_type: detalle.origen_detalle_type,
        origen_detalle_id: detalle.origen_detalle_id
      }
    end

    def impacto_asiento_banco(asiento, cuenta_id)
      return BigDecimal('0') unless asiento

      lineas = asiento.detalles_asientos_contables.where(cuenta_contable_auxiliar_id: cuenta_id).to_a
      raise ErrorOperacion, 'El asiento de revaluación de apertura no tiene exactamente una línea bancaria.' unless lineas.one?

      monto_firmado(lineas.first)
    end

    def importes_revaluacion_fx(diferencia)
      importe = diferencia.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      {
        ganancia_revaluacion_fx: importe.positive? ? importe : BigDecimal('0'),
        perdida_revaluacion_fx: importe.negative? ? importe.abs : BigDecimal('0')
      }
    end

    def validar_transitos_fx!(conciliacion, registros)
      unless registros.all? { |t| t.divisa_id_snapshot == conciliacion.divisa_id &&
          t.divisa_codigo_snapshot == conciliacion.divisa_codigo_snapshot && TransitosBancarios.new.vigente?(t) }
        raise ErrorOperacion, 'Un tránsito FX no conserva evidencia histórica verificable.'
      end
    end

    def transito_sin_revaluaciones(movimientos, conciliacion, asiento_adicional = nil)
      ids = [conciliacion.asiento_revaluacion_apertura_id, conciliacion.asiento_revaluacion_cierre_id,
        conciliacion.asiento_reversa_revaluacion_id, asiento_adicional&.id].compact.uniq
      eventos_revaluacion = ::ContabilizacionAutomatica.where(
        evento_key: 'revaluacion_bancaria_fx', origen_type: 'ConciliacionBancaria', estado: 'procesada'
      ).select(:cabeza_asiento_contable_id)
      filtrados = movimientos.where.not(cabezas_asientos_contables: { id: eventos_revaluacion })
      ids.any? ? filtrados.where.not(cabezas_asientos_contables: { id: ids }) : filtrados
    end

    def evidencia_conciliable_fx?(conciliacion, evidencia, fecha_libro = nil)
      return false unless evidencia && evidencia.es_moneda_funcional_snapshot == false
      evidencia.divisa_id.to_s == conciliacion.divisa_id.to_s &&
        evidencia.divisa_codigo_snapshot.to_s == conciliacion.divisa_codigo_snapshot.to_s &&
        evidencia.importe_divisa.to_d.positive? && evidencia.tasa_aplicada.to_d.positive? &&
        evidencia.fecha_tasa.present? && (!fecha_libro || evidencia.fecha_tasa == fecha_libro.to_date)
    end

    def codigo_divisa(divisa)
      (divisa&.code.presence || divisa&.simbolo.presence || divisa&.nombre).to_s
    end

    def decimal_tasa!(value, campo)
      tasa = BigDecimal(value.to_s).round(10, BigDecimal::ROUND_HALF_UP)
      raise ErrorOperacion, "El campo #{campo} debe ser una tasa decimal finita positiva." unless tasa.finite? && tasa.positive?
      raise ErrorOperacion, "El campo #{campo} excede el máximo permitido." if tasa > BigDecimal('9999999999.9999999999')
      tasa
    rescue ArgumentError, TypeError
      raise ErrorOperacion, "El campo #{campo} debe ser una tasa decimal válida."
    end

    SIGNED_AMOUNT_SQL = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric - COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'.freeze

    def detalle_vigente?(conciliacion, detalle, cabeza)
      if detalle && TransitosBancarios.new.arrastrados(conciliacion).exists?(detalle_asiento_contable_id: detalle.id)
        return cabeza&.estado? && cabeza.is_validated? && TransitosBancarios.new.arrastrados(conciliacion)
          .includes(detalle_asiento_contable: :cabeza_asiento_contable).any? { |t| t.detalle_asiento_contable_id == detalle.id && TransitosBancarios.new.vigente?(t) }
      end
      cabeza&.estado? && cabeza.is_validated? && detalle.cuenta_contable_auxiliar_id == conciliacion.cuenta_contable_id &&
        cabeza.fecha_equivalente && (conciliacion.fecha_desde..conciliacion.fecha_hasta).cover?(cabeza.fecha_equivalente) &&
        cabeza.periodo_fiscal_id == conciliacion.periodo_fiscal_id && detalle.valor_debito.nil? != detalle.valor_credito.nil?
    end

    def importe_partida_gl(conciliacion, detalle)
      return monto_firmado(detalle) if conciliacion.configuracion_moneda_extranjera_id.blank?
      detalle.evidencia_moneda_detalle_asiento.importe_divisa.to_d * (detalle.valor_debito.present? ? 1 : -1)
    end

    def snapshot_match_vigente?(match)
      detalle = match.detalle_asiento_contable
      cabeza = detalle&.cabeza_asiento_contable
      cabeza && iguales?(match.monto_snapshot, monto_firmado(detalle)) &&
        match.fecha_libro_snapshot == cabeza.fecha_equivalente &&
        match.codigo_asiento_snapshot == cabeza.codigo.to_s
    end

    def validar_detalle_emparejable!(conciliacion, partida, detalle, cabeza, comparar_importe: true, existente: false)
      raise ErrorOperacion, 'El asiento de la línea GL debe estar activo y validado.' unless cabeza&.estado? && cabeza.is_validated?
      raise ErrorOperacion, 'La línea GL no pertenece a la cuenta bancaria conciliada.' unless detalle.cuenta_contable_auxiliar_id == conciliacion.cuenta_contable_id
      arrastrado = TransitosBancarios.new.arrastrados(conciliacion).includes(detalle_asiento_contable: :cabeza_asiento_contable)
        .find_by(detalle_asiento_contable_id: detalle.id)
      valido_arrastre = arrastrado && TransitosBancarios.new.vigente?(arrastrado)
      raise ErrorOperacion, 'La fecha de la línea GL está fuera del rango conciliado.' unless valido_arrastre || (cabeza.fecha_equivalente && (conciliacion.fecha_desde..conciliacion.fecha_hasta).cover?(cabeza.fecha_equivalente))
      raise ErrorOperacion, 'El asiento de la línea GL pertenece a otro período fiscal.' unless valido_arrastre || cabeza.periodo_fiscal_id == conciliacion.periodo_fiscal_id
      raise ErrorOperacion, 'La línea GL no tiene un único importe válido.' if detalle.valor_debito.nil? == detalle.valor_credito.nil?
      if conciliacion.configuracion_moneda_extranjera_id.present?
        evidencia = detalle.evidencia_moneda_detalle_asiento
        raise ErrorOperacion, 'La línea GL no tiene un snapshot de divisa verificable para esta conciliación.' unless evidencia_conciliable_fx?(conciliacion, evidencia, cabeza.fecha_equivalente)
        monto_fx = evidencia.importe_divisa.to_d * (detalle.valor_debito.present? ? 1 : -1)
        raise ErrorOperacion, 'El importe en divisa del extracto debe coincidir exactamente con el importe GL de la misma divisa.' if comparar_importe && !iguales?(monto_fx, partida.monto)
      else
        raise ErrorOperacion, 'El importe de la partida no coincide exactamente con la línea GL seleccionada.' if comparar_importe && !iguales?(monto_firmado(detalle), partida.monto)
      end
      raise ErrorOperacion, 'La línea GL ya está emparejada en otra conciliación abierta o cerrada.' if !existente && ::ConciliacionBancariaMatch.activos.exists?(detalle_asiento_contable_id: detalle.id)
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
          codigo_divisa(banco.divisa) == conciliacion.divisa_codigo_snapshot &&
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
      (detalle.valor_debito_decimal || detalle.valor_debito || 0).to_d -
        (detalle.valor_credito_decimal || detalle.valor_credito || 0).to_d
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
      politica_fx = conciliacion.configuracion_moneda_extranjera&.politicas_monedas_extranjeras&.find_by(evento_key: 'conciliacion_bancaria_fx')
      {
        id: conciliacion.id,
        estado: conciliacion.estado,
        cuenta_bancaria: { id: conciliacion.cuenta_bancaria_id, descripcion: conciliacion.cuenta_bancaria_descripcion_snapshot,
          numero_cuenta: conciliacion.numero_cuenta_snapshot, cuenta_contable_id: conciliacion.cuenta_contable_id,
          codigo: conciliacion.cuenta_contable_codigo_snapshot, descripcion_contable: conciliacion.cuenta_contable_descripcion_snapshot },
        divisa: { id: conciliacion.divisa_id, code: conciliacion.divisa_codigo_snapshot },
        moneda_extranjera: conciliacion.configuracion_moneda_extranjera_id.present? ? {
          configuracion_id: conciliacion.configuracion_moneda_extranjera_id,
          version: conciliacion.configuracion_moneda_extranjera&.version,
          fuente_tasa: conciliacion.fuente_tasa_snapshot,
          tasa_apertura: decimal_rate_string(conciliacion.tasa_apertura_snapshot), fecha_tasa_apertura: conciliacion.fecha_tasa_apertura,
          tasa_cierre: conciliacion.tasa_cierre_snapshot && decimal_rate_string(conciliacion.tasa_cierre_snapshot),
          fecha_tasa_cierre: conciliacion.fecha_tasa_cierre,
          tratamiento_apertura: politica_fx&.tratamiento_apertura,
          tratamiento_cierre: politica_fx&.tratamiento_cierre,
          politica_reversa: politica_fx&.politica_reversa,
          saldo_inicial_funcional: decimal_string(conciliacion.saldo_inicial_funcional_snapshot),
          saldo_final_funcional: conciliacion.saldo_final_funcional_snapshot && decimal_string(conciliacion.saldo_final_funcional_snapshot),
          asiento_revaluacion_apertura_id: conciliacion.asiento_revaluacion_apertura_id,
          asiento_revaluacion_cierre_id: conciliacion.asiento_revaluacion_cierre_id,
          asiento_reversa_revaluacion_id: conciliacion.asiento_reversa_revaluacion_id,
          reversion: conciliacion.reversion_conciliacion_bancaria && {
            fecha_efectiva: conciliacion.reversion_conciliacion_bancaria.fecha_efectiva,
            asiento_id: conciliacion.reversion_conciliacion_bancaria.cabeza_asiento_contable_id
          }
        } : nil,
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
      activos = historial_matches.select(&:activo?)
      match = activos.first
      {
        id: partida.id, fecha: partida.fecha, referencia: partida.referencia, descripcion: partida.descripcion,
        monto: decimal_string(partida.monto), usuario_creador_id: partida.usuario_creador_id,
        cargo_bancario: IdentificadorCargosBancarios.serializar(partida.identificacion_cargo_bancario),
        match: match && serializar_match(match),
        matches_activos: activos.map { |item| serializar_match(item) },
        historial_matches: historial_matches.map { |item| serializar_match(item) }
      }
    end

    def resultado_actual(conciliacion)
      return resultado_actual_fx(conciliacion) if conciliacion.configuracion_moneda_extranjera_id.present?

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
        if conciliacion.configuracion_moneda_extranjera_id.nil?
          transito += TransitosBancarios.new.arrastrados(conciliacion)
            .where.not(detalle_asiento_contable_id: detalle_ids).sum(:monto_snapshot).to_d
        end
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

    def resultado_actual_fx(conciliacion)
      partidas = conciliacion.partidas_extractos_bancarios.to_a
      saldo_extracto = conciliacion.saldo_inicial_extracto.to_d + partidas.sum { |partida| partida.monto.to_d }
      diferencia_extracto = saldo_extracto - conciliacion.saldo_final_extracto.to_d
      matches = ::ConciliacionBancariaMatch.activos.joins(:partida_extracto_bancario)
        .where(partidas_extractos_bancarios: { conciliacion_bancaria_id: conciliacion.id })
      pendientes = partidas.count { |partida| !partida.conciliaciones_bancarias_matches.any?(&:activo?) }
      libro_inicio = conciliacion.estado == 'cerrada' ? conciliacion.saldo_libro_inicial.to_d : saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_desde - 1)
      libro_final = conciliacion.estado == 'cerrada' ? conciliacion.saldo_libro_final.to_d : saldo_libro(conciliacion.cuenta_contable_id, conciliacion.fecha_hasta)
      sin_clasificar = 0
      transito = if conciliacion.estado == 'cerrada'
        conciliacion.movimientos_gl_transito.to_d
      else
        ids = matches.pluck(:detalle_asiento_contable_id)
        anteriores = TransitosBancarios.new.arrastrados(conciliacion).to_a
        actuales = ::TransitoBancario.where(conciliacion_bancaria_id: conciliacion.id)
          .where.not(detalle_asiento_contable_id: ids).to_a
        movimientos = movimientos_gl(conciliacion.cuenta_contable_id, conciliacion.fecha_desde, conciliacion.fecha_hasta)
          .where.not(detalles_asientos_contables: { id: ids })
        pendientes = transito_sin_revaluaciones(movimientos, conciliacion).pluck('detalles_asientos_contables.id')
        sin_clasificar = (pendientes - actuales.map(&:detalle_asiento_contable_id)).size
        (anteriores.reject { |t| ids.include?(t.detalle_asiento_contable_id) } + actuales).sum(&:monto_snapshot)
      end
      banco_ajustado = conciliacion.saldo_final_funcional_snapshot.present? ?
        conciliacion.saldo_final_funcional_snapshot.to_d + transito : nil
      diferencia = banco_ajustado && banco_ajustado - libro_final
      {
        saldo_libro_inicial: decimal_string(libro_inicio),
        saldo_libro_apertura_snapshot: decimal_string(conciliacion.saldo_libro_apertura_snapshot),
        diferencia_saldo_apertura: decimal_string(libro_inicio - conciliacion.saldo_libro_apertura_snapshot.to_d),
        saldo_libro_final: decimal_string(libro_final), movimientos_gl_transito: decimal_string(transito),
        saldo_banco_ajustado: banco_ajustado && decimal_string(banco_ajustado),
        diferencia: diferencia && decimal_string(diferencia),
        saldo_extracto_calculado: decimal_string(saldo_extracto),
        diferencia_movimientos_extracto: decimal_string(diferencia_extracto),
        partidas_extracto_pendientes: pendientes, movimientos_sin_clasificar: sin_clasificar,
        cuadra: !!diferencia && iguales?(diferencia, 0) && iguales?(diferencia_extracto, 0) &&
          iguales?(libro_inicio, conciliacion.saldo_libro_apertura_snapshot) && pendientes.zero? && sin_clasificar.zero?,
        cerrado: conciliacion.estado == 'cerrada', requiere_tasa_cierre: conciliacion.tasa_cierre_snapshot.blank?
      }
    end

    def serializar_match(match)
      detalle = match.detalle_asiento_contable
      cabeza = detalle.cabeza_asiento_contable
      { id: match.id, detalle_asiento_contable_id: detalle.id, cabeza_asiento_contable_id: cabeza.id,
        codigo_asiento: match.codigo_asiento_snapshot, fecha_libro: match.fecha_libro_snapshot,
        referencia_extracto: match.referencia_snapshot, fecha_extracto: match.fecha_extracto_snapshot,
        creado_at: match.created_at,
        monto: decimal_string(match.monto_snapshot), divisa_id_snapshot: match.divisa_id_snapshot,
        divisa_codigo_snapshot: match.divisa_codigo_snapshot,
        monto_divisa_snapshot: match.monto_divisa_snapshot && decimal_string(match.monto_divisa_snapshot),
        tasa_snapshot: match.tasa_snapshot && decimal_rate_string(match.tasa_snapshot), usuario_id: match.usuario_id,
        usuario_desvinculador_id: match.usuario_desvinculador_id,
        activo: match.activo?, desvinculado_at: match.desvinculado_at }
    end

    def decimal_string(value)
      value.to_d.round(6).to_s('F')
    end

    def decimal_rate_string(value)
      value.to_d.round(10, BigDecimal::ROUND_HALF_UP).to_s('F')
    end
  end
end
