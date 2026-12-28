require 'bigdecimal'
require 'set'

module Contabilidad
  # Reconstruye unidades y valor en libros desde una apertura aprobada. Las tasas
  # de cierre provienen de conciliaciones FX cerradas, nunca del catálogo actual.
  class EfectivoFxEfe
    CERO = BigDecimal('0').freeze
    ROLES_REVALUACION = %w[banco_ganancia_revaluacion_fx banco_perdida_revaluacion_fx].freeze

    def evaluar(cuentas_ids:, desde:, hasta:)
      problemas = {}
      apertura = ::AperturaEfectivoDivisa.includes(:periodo_fiscal,
        configuracion_flujo_efectivo: :cuentas_efectivo_configuradas, detalles: :detalle_asiento_contable)
        .find_by(estado: 'aprobada')
      unless apertura
        registrar(problemas, 'apertura_fx_ausente', 'Apruebe una posición inicial FX antes de calcular el efecto cambiario.')
        return resultado(problemas)
      end

      corte = apertura.periodo_fiscal&.fecha_inicio
      if corte.nil? || corte > desde
        registrar(problemas, 'apertura_fx_posterior_al_rango', 'La apertura FX debe tener un corte no posterior al inicio del rango.',
          apertura_efectivo_divisa_id: apertura.id)
        return resultado(problemas)
      end
      cuentas = cuentas_ids.to_set
      config = apertura.configuracion_flujo_efectivo
      cuentas_apertura = config&.cuentas_efectivo_configuradas&.map(&:cuenta_contable_id)&.to_set || Set.new
      if !config&.publicada_at || (cuentas_apertura - cuentas).any?
        registrar(problemas, 'configuracion_cuentas_fx_difiere_de_apertura',
          'El rango no puede omitir auxiliares de la configuración publicada de apertura.',
          apertura_efectivo_divisa_id: apertura.id, cuentas_contables_ids: (cuentas_apertura - cuentas).to_a)
      end
      cuentas_nuevas = cuentas - cuentas_apertura

      posiciones = apertura.detalles.to_a
      if posiciones.empty? || posiciones.any? { |posicion| !cuentas.include?(posicion.cuenta_contable_id) || posicion.liberada_at.present? }
        registrar(problemas, 'posicion_apertura_fx_invalida', 'La apertura aprobada debe conservar sus posiciones activas dentro de los auxiliares efectivos.',
          apertura_efectivo_divisa_id: apertura.id)
      end
      lineas = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .includes(:evidencia_moneda_detalle_asiento, cabeza_asiento_contable: :contabilizacion_automatica)
        .where(cuenta_contable_auxiliar_id: cuentas.to_a,
          cabezas_asientos_contables: { estado: true, is_validated: true })
        .where('cabezas_asientos_contables.fecha_equivalente <= ?', hasta.end_of_day)
        .order('cabezas_asientos_contables.fecha_equivalente', 'cabezas_asientos_contables.id', 'detalles_asientos_contables.id').to_a
      anteriores, posteriores = lineas.partition { |linea| linea.cabeza_asiento_contable.fecha_equivalente.to_date < corte }
      anteriores_nuevas = anteriores.select { |linea| cuentas_nuevas.include?(linea.cuenta_contable_auxiliar_id) }
      if anteriores_nuevas.any?
        registrar(problemas, 'cuenta_nueva_con_historia_sin_apertura',
          'Un auxiliar agregado a la configuración tiene historia anterior al corte sin una apertura aprobada. Revise su posición inicial.',
          cuentas_contables_ids: anteriores_nuevas.map(&:cuenta_contable_auxiliar_id).uniq,
          detalles_asiento_contable_ids: anteriores_nuevas.first(100).map(&:id))
      end

      estados = {}
      monedas_por_cuenta = Hash.new { |hash, id| hash[id] = Set.new }
      posiciones.each do |posicion|
        clave = [posicion.cuenta_contable_id, posicion.divisa_id]
        if estados.key?(clave) || posicion.unidades.to_d <= 0 || posicion.tasa_aplicada.to_d <= 0 ||
            (posicion.unidades.to_d * posicion.tasa_aplicada.to_d).round(6, BigDecimal::ROUND_HALF_UP) != posicion.importe_funcional.to_d.round(6)
          registrar(problemas, 'posicion_apertura_fx_invalida', 'La posición aprobada debe ser única y conservar su conversión histórica.',
            apertura_efectivo_divisa_detalle_id: posicion.id, cuenta_contable_id: posicion.cuenta_contable_id, divisa_id: posicion.divisa_id)
          next
        end
        estados[clave] = { unidades: posicion.unidades.to_d, libro: posicion.importe_funcional.to_d,
          codigo: posicion.divisa_codigo_snapshot }
        monedas_por_cuenta[clave.first] << clave.last
      end

      cierres = ::ConciliacionBancaria.where(cuenta_contable_id: cuentas.to_a, estado: 'cerrada')
        .includes(:configuracion_moneda_extranjera, :asiento_revaluacion_apertura, :asiento_revaluacion_cierre,
          :reversion_conciliacion_bancaria).to_a
      cierres.select { |cierre| cierre.configuracion_moneda_extranjera_id.present? }
        .group_by { |cierre| [cierre.cuenta_contable_id, cierre.divisa_id] }.each do |(cuenta_id, divisa_id), grupo|
        bancos = grupo.map(&:cuenta_bancaria_id).compact.uniq
        next if bancos.one?
        registrar(problemas, 'identidad_bancaria_fx_ambigua',
          'Un auxiliar y divisa deben identificar una sola cuenta bancaria histórica.',
          cuenta_contable_id: cuenta_id, divisa_id: divisa_id, cuentas_bancarias_ids: bancos)
      end
      cierres_por_corte = cierres.group_by { |cierre| [cierre.cuenta_contable_id, cierre.divisa_id, cierre.fecha_hasta] }
      revaluaciones = indexar_revaluaciones(cierres)
      matches = indexar_matches(cierres.select { |cierre| [desde - 1, hasta].include?(cierre.fecha_hasta) })
      lineas_por_cuenta = lineas.group_by(&:cuenta_contable_auxiliar_id)
      lineas_efecto = []
      lineas_resultado = []
      cuentas_resultado = Set.new
      fuentes_cierre = Set.new
      moneda_funcional_ids = validar_historia!(problemas, posiciones, anteriores, corte, monedas_por_cuenta)
      flujos_fx = Hash.new(CERO)
      antes_rango, rango = posteriores.partition { |linea| linea.cabeza_asiento_contable.fecha_equivalente.to_date < desde }
      iniciales = {}
      [antes_rango, rango].each_with_index do |grupo, indice|
        if indice == 1
          iniciales = estados.transform_values(&:dup)
          unless desde == corte
            iniciales.each do |(cuenta_id, divisa_id), estado|
              validar_corte!(problemas, cierres_por_corte, fuentes_cierre, cuenta_id, divisa_id, desde - 1, estado,
                lineas_por_cuenta, revaluaciones, matches)
            end
          end
        end
        grupo.each do |linea|
          cabeza = linea.cabeza_asiento_contable
          posting = cabeza.contabilizacion_automatica
          neto = importe_gl(linea)
          if posting&.evento_key == 'revaluacion_bancaria_fx'
            vinculo = revaluaciones[cabeza.id]
            unless revaluacion_valida?(linea, posting, vinculo) && estados.key?([linea.cuenta_contable_auxiliar_id, vinculo[:cierre].divisa_id])
              registrar(problemas, 'revaluacion_fx_sin_vinculo', 'La revaluación debe enlazar una conciliación FX cerrada y su posting histórico.',
                detalle_asiento_contable_id: linea.id, asiento_contable_id: cabeza.id)
              next
            end
            estado = estados.fetch([linea.cuenta_contable_auxiliar_id, vinculo[:cierre].divisa_id])
            estado[:libro] += neto
            if indice == 1
              lineas_efecto << linea.id
              contrapartida = cabeza.detalles_asientos_contables.find { |item| item.id != linea.id }
              cuentas_resultado << contrapartida.cuenta_contable_auxiliar_id
              lineas_resultado << contrapartida.id
            end
            next
          end

          evidencia = linea.evidencia_moneda_detalle_asiento
          unless evidencia_valida?(linea, evidencia)
            registrar(problemas, 'movimiento_efectivo_sin_evidencia_fx',
              'Cada movimiento de efectivo debe conservar divisa, tasa, fecha e importe funcional verificables.',
              detalle_asiento_contable_id: linea.id, asiento_contable_id: cabeza.id, cuenta_contable_id: linea.cuenta_contable_auxiliar_id)
            next
          end
          if evidencia.es_moneda_funcional_snapshot
            moneda_funcional_ids << evidencia.divisa_id
            monedas_por_cuenta[linea.cuenta_contable_auxiliar_id] << evidencia.divisa_id
            next
          end
          clave = [linea.cuenta_contable_auxiliar_id, evidencia.divisa_id]
          monedas_por_cuenta[clave.first] << clave.last
          estado = estados[clave] ||= { unidades: CERO, libro: CERO, codigo: evidencia.divisa_codigo_snapshot }
          if estado[:codigo].to_s != evidencia.divisa_codigo_snapshot.to_s
            registrar(problemas, 'codigo_divisa_fx_incompatible', 'El código de la divisa cambió entre snapshots del mismo auxiliar.',
              detalle_asiento_contable_id: linea.id, cuenta_contable_id: clave.first, divisa_id: clave.last)
            next
          end
          estado[:unidades] += (neto.positive? ? 1 : -1) * evidencia.importe_divisa.to_d
          estado[:libro] += neto
          flujos_fx[clave] += neto if indice == 1
        end
      end

      cierres.select { |cierre| cierre.fecha_hasta == hasta && cierre.configuracion_moneda_extranjera_id.present? }.each do |cierre|
        clave = [cierre.cuenta_contable_id, cierre.divisa_id]
        estados[clave] ||= { unidades: CERO, libro: CERO, codigo: cierre.divisa_codigo_snapshot }
        monedas_por_cuenta[clave.first] << clave.last
      end
      if moneda_funcional_ids.length > 1 || !(moneda_funcional_ids & estados.keys.map(&:last).to_set).empty?
        registrar(problemas, 'moneda_funcional_incompatible', 'Los snapshots no identifican una única moneda funcional distinta de las divisas FX.')
      end
      # Un cierre bancario guarda el saldo GL del auxiliar completo. No permite
      # atribuir ese saldo a varias divisas del mismo auxiliar.
      cuentas_multimoneda = estados.keys.map(&:first).uniq.select { |id| monedas_por_cuenta[id].length > 1 }
      if cuentas_multimoneda.any?
        registrar(problemas, 'auxiliar_fx_multimoneda_ambiguo',
          'Separe los auxiliares por divisa: el cierre bancario conserva un solo saldo GL por auxiliar.',
          cuentas_contables_ids: cuentas_multimoneda)
      end
      sin_evidencia = cuentas_nuevas.reject do |cuenta_id|
        lineas_por_cuenta.fetch(cuenta_id, []).any? { |linea| evidencia_valida?(linea, linea.evidencia_moneda_detalle_asiento) } ||
          cierres.any? { |cierre| cierre.cuenta_contable_id == cuenta_id && cierre.fecha_hasta == hasta && cierre.configuracion_moneda_extranjera_id.present? }
      end
      if sin_evidencia.any?
        registrar(problemas, 'cuenta_nueva_sin_evidencia_fx',
          'Los auxiliares nuevos requieren historia GL desde cero y evidencia monetaria o un cierre bancario FX verificable.',
          cuentas_contables_ids: sin_evidencia.to_a)
      end
      efecto = CERO
      estados.each do |(cuenta_id, divisa_id), estado|
        inicial = iniciales.fetch([cuenta_id, divisa_id], { unidades: CERO, libro: CERO, codigo: estado[:codigo] })
        validar_corte!(problemas, cierres_por_corte, fuentes_cierre, cuenta_id, divisa_id, hasta, estado,
          lineas_por_cuenta, revaluaciones, matches)
        efecto += calcular_efecto(inicial: inicial[:libro], final: estado[:libro], flujo: flujos_fx[[cuenta_id, divisa_id]])
      end
      resultado(problemas, apertura_id: apertura.id, cierres_ids: fuentes_cierre.to_a.sort,
        lineas_efecto_ids: lineas_efecto, cuentas_resultado_ids: cuentas_resultado.to_a.sort,
        lineas_resultado_ids: lineas_resultado,
        efecto: efecto.round(6, BigDecimal::ROUND_HALF_UP))
    end

    private

    def validar_historia!(problemas, posiciones, anteriores, corte, monedas_por_cuenta)
      moneda_funcional_ids = Set.new
      por_cuenta = posiciones.group_by(&:cuenta_contable_id)
      anteriores.group_by(&:cuenta_contable_auxiliar_id).each do |cuenta_id, lineas|
        posiciones_cuenta = por_cuenta[cuenta_id]
        if posiciones_cuenta.present?
          ids = posiciones_cuenta.map(&:detalle_asiento_contable_id).sort
          unless lineas.map(&:id).sort == ids && posiciones_cuenta.all? { |posicion|
            gl = posicion.detalle_asiento_contable
            cabeza = gl&.cabeza_asiento_contable
            cabeza && cabeza.estado && cabeza.is_validated && cabeza.tipo == AsientoContable.manual &&
              cabeza.fecha_equivalente.to_date < corte && cabeza.comentario.to_s.strip.upcase.start_with?('APERTURA EFECTIVO FX:') &&
              gl.cuenta_contable_auxiliar_id == cuenta_id && importe_gl(gl) == posicion.importe_funcional.to_d.round(6) &&
              posicion.fecha_tasa == corte && posicion.fuente_tasa == 'manual'
          }
            registrar(problemas, 'historia_apertura_fx_incompatible',
              'La historia GL anterior al corte debe coincidir exactamente con las líneas de apertura aprobadas.', cuenta_contable_id: cuenta_id)
          end
        else
          lineas.each do |linea|
            evidencia = linea.evidencia_moneda_detalle_asiento
            if evidencia_valida?(linea, evidencia) && evidencia.es_moneda_funcional_snapshot
              moneda_funcional_ids << evidencia.divisa_id
              monedas_por_cuenta[cuenta_id] << evidencia.divisa_id
              next
            end

            registrar(problemas, 'historia_efectivo_sin_moneda_verificable',
              'La historia anterior al corte requiere evidencia funcional o una posición FX aprobada.',
              cuenta_contable_id: cuenta_id, detalle_asiento_contable_id: linea.id)
          end
        end
      end
      ids_anteriores = anteriores.map(&:id).to_set
      posiciones.each do |posicion|
        next if ids_anteriores.include?(posicion.detalle_asiento_contable_id)
        registrar(problemas, 'historia_apertura_fx_incompatible', 'Una posición aprobada ya no tiene su línea GL válida antes del corte.',
          apertura_efectivo_divisa_detalle_id: posicion.id, detalle_asiento_contable_id: posicion.detalle_asiento_contable_id)
      end
      moneda_funcional_ids
    end

    def indexar_revaluaciones(cierres)
      cierres.each_with_object({}) do |cierre, indice|
        { 1 => cierre.asiento_revaluacion_apertura, 2 => cierre.asiento_revaluacion_cierre,
          3 => cierre.reversion_conciliacion_bancaria&.cabeza_asiento_contable }.each do |revision, asiento|
          next unless asiento
          # Un mismo asiento no puede justificar dos conciliaciones.
          indice[asiento.id] = indice.key?(asiento.id) ? nil : { cierre: cierre, revision: revision }
        end
      end
    end

    def indexar_matches(cierres)
      return {} if cierres.empty?

      ::ConciliacionBancariaMatch.activos.joins(:partida_extracto_bancario)
        .where(partidas_extractos_bancarios: { conciliacion_bancaria_id: cierres.map(&:id) })
        .pluck('partidas_extractos_bancarios.conciliacion_bancaria_id',
          'conciliaciones_bancarias_matches.detalle_asiento_contable_id')
        .each_with_object(Hash.new { |hash, id| hash[id] = Set.new }) { |(id, detalle_id), hash| hash[id] << detalle_id }
    end

    def revaluacion_valida?(linea, posting, vinculo)
      return false unless vinculo && ROLES_REVALUACION.include?(linea.rol_contable.to_s)
      cierre = vinculo[:cierre]
      return false unless posting.procesada? && posting.procesada_historicamente? && posting.origen_type == 'ConciliacionBancaria' &&
        posting.origen_id == cierre.id && posting.revision == vinculo[:revision] && posting.plantilla_key == 'revaluacion_bancaria_fx' &&
        posting.plantilla_version.to_i.positive? && posting.fecha.present? &&
        posting.cabeza_asiento_contable_id == linea.cabeza_asiento_contable_id &&
        linea.cuenta_contable_auxiliar_id == cierre.cuenta_contable_id && linea.origen_type == 'ConciliacionBancaria' && linea.origen_id == cierre.id
      fecha = case vinculo[:revision]
      when 1 then cierre.fecha_desde
      when 2 then cierre.fecha_hasta
      when 3
        reversion = cierre.reversion_conciliacion_bancaria
        return false unless reversion && reversion.contabilizacion_automatica_id == posting.id &&
          reversion.cabeza_asiento_contable_id == linea.cabeza_asiento_contable_id && cierre.asiento_reversa_revaluacion_id == reversion.cabeza_asiento_contable_id &&
          cierre.asiento_revaluacion_cierre
        originales = cierre.asiento_revaluacion_cierre.detalles_asientos_contables.select do |item|
          item.cuenta_contable_auxiliar_id == cierre.cuenta_contable_id && item.rol_contable == linea.rol_contable
        end
        return false unless originales.one? && importe_gl(originales.first) == -importe_gl(linea)
        reversion.fecha_efectiva
      end
      return false unless fecha && linea.cabeza_asiento_contable.fecha_equivalente.to_date == fecha.to_date && posting.fecha.to_date == fecha.to_date
      importe = importe_gl(linea)
      signo = linea.rol_contable == 'banco_ganancia_revaluacion_fx' ? 1 : -1
      signo *= -1 if vinculo[:revision] == 3
      lineas = linea.cabeza_asiento_contable.detalles_asientos_contables.to_a
      contrapartida = lineas.reject { |item| item.id == linea.id }
      rol_resultado = linea.rol_contable == 'banco_ganancia_revaluacion_fx' ? 'ganancia_no_realizada_fx' : 'perdida_no_realizada_fx'
      lineas.count { |item| item.cuenta_contable_auxiliar_id == cierre.cuenta_contable_id } == 1 &&
        contrapartida.one? && contrapartida.first.rol_contable == rol_resultado &&
        contrapartida.first.cuenta_contable_auxiliar&.tipo == 'N' && importe_gl(contrapartida.first) == -importe && importe * signo > 0
    end

    def validar_corte!(problemas, cierres_por_corte, fuentes, cuenta_id, divisa_id, fecha, estado, lineas_por_cuenta, revaluaciones, matches)
      candidatos = cierres_por_corte.fetch([cuenta_id, divisa_id, fecha], [])
      unless candidatos.one?
        registrar(problemas, 'cierre_fx_sin_tasa_verificable',
          'Se requiere una única conciliación FX cerrada en la fecha de corte para verificar la tasa y el saldo.',
          cuenta_contable_id: cuenta_id, divisa_id: divisa_id, fecha_corte: fecha.iso8601)
        return
      end
      cierre = candidatos.first
      politica = cierre.configuracion_moneda_extranjera&.politicas_monedas_extranjeras&.find_by(evento_key: 'conciliacion_bancaria_fx')
      tasa = cierre.tasa_cierre_snapshot.to_d
      transitos = cobertura_transitos_fx(cierre)
      unidades_transito = transitos&.sum(&:monto_divisa_snapshot)
      esperado = (cierre.saldo_final_extracto.to_d * tasa).round(6, BigDecimal::ROUND_HALF_UP)
      valido = transitos && cierre.configuracion_moneda_extranjera&.publicada_at.present? && politica &&
        cierre.configuracion_moneda_extranjera.vigente_desde.present? && cierre.configuracion_moneda_extranjera.vigente_desde <= fecha &&
        %w[tasa_cambio_por_fecha captura_manual].include?(cierre.fuente_tasa_snapshot) &&
        politica.fuente_tasa == cierre.fuente_tasa_snapshot &&
        (cierre.fuente_tasa_snapshot != 'tasa_cambio_por_fecha' || cierre.tasa_cambio_cierre_id.present?) &&
        cierre.fecha_tasa_cierre == fecha && tasa.positive? && cierre.divisa_codigo_snapshot.present? &&
        cierre.divisa_codigo_snapshot.to_s == estado[:codigo].to_s &&
        cierre.saldo_final_extracto.present? &&
        (cierre.saldo_final_extracto.to_d + unidades_transito).round(6) == estado[:unidades].round(6) &&
        cierre.saldo_final_funcional_snapshot.present? && cierre.saldo_final_funcional_snapshot.to_d.round(6) == esperado &&
        cierre.movimientos_gl_transito.present? &&
        cierre.movimientos_gl_transito.to_d == transitos.sum(&:monto_snapshot) &&
        cierre.diferencia_cierre.present? && cierre.diferencia_cierre.to_d.zero? && cierre.saldo_libro_final.present? &&
        cierre.saldo_libro_final.to_d.round(6) == estado[:libro].round(6) &&
        (esperado + transitos.sum(&:monto_snapshot)).round(6) == estado[:libro].round(6)
      if valido
        ids_transitos = transitos.map(&:detalle_asiento_contable_id).to_set
        pendientes = lineas_por_cuenta.fetch(cuenta_id, []).select do |linea|
          cabeza = linea.cabeza_asiento_contable
          next false unless (cierre.fecha_desde..cierre.fecha_hasta).cover?(cabeza.fecha_equivalente.to_date)
          next false if matches.fetch(cierre.id, Set.new).include?(linea.id)
          next false if ids_transitos.include?(linea.id)

          posting = cabeza.contabilizacion_automatica
          !(posting&.evento_key == 'revaluacion_bancaria_fx' && revaluacion_valida?(linea, posting, revaluaciones[cabeza.id]))
        end
        if pendientes.any?
          registrar(problemas, 'cierre_fx_con_movimientos_sin_conciliar',
            'El cierre contiene movimientos GL sin match aunque su tránsito neto sea cero.',
            conciliacion_bancaria_id: cierre.id, detalles_asiento_contable_ids: pendientes.first(100).map(&:id))
          return
        end
        fuentes << cierre.id
      else
        registrar(problemas, 'cierre_fx_no_conciliado',
          'El cierre FX debe conservar tasa, saldo en divisa y valor funcional conciliados con el mayor y la cobertura histórica de tránsitos.',
          conciliacion_bancaria_id: cierre.id, cuenta_contable_id: cuenta_id, divisa_id: divisa_id, fecha_corte: fecha.iso8601)
      end
    end

    # El cierre conserva la cobertura a su fecha, aunque un tránsito se empareje
    # después. No se reconstruye desde los matches actuales ni desde el neto.
    def cobertura_transitos_fx(cierre)
      snapshot = cierre.cobertura_transitos_snapshot
      return unless snapshot.is_a?(Hash) && snapshot['version'] == 2 && snapshot['filas'].is_a?(Array)

      filas = snapshot['filas']
      return unless filas.all? { |fila| fila.is_a?(Array) && fila.length == 10 && fila.first.is_a?(Integer) }
      ids = filas.map(&:first)
      return unless ids.uniq.size == ids.size

      registros = ::TransitoBancario.includes(:conciliacion_bancaria,
        detalle_asiento_contable: [:cabeza_asiento_contable, :evidencia_moneda_detalle_asiento])
        .where(detalle_asiento_contable_id: ids).to_a
      return unless registros.size == ids.size && registros.all? do |t|
        origen = t.conciliacion_bancaria
        origen&.estado == 'cerrada' && origen.cuenta_contable_id == cierre.cuenta_contable_id &&
          origen.cuenta_bancaria_id == cierre.cuenta_bancaria_id && origen.divisa_id == cierre.divisa_id &&
          origen.configuracion_moneda_extranjera_id.present? && origen.fecha_hasta <= cierre.fecha_hasta &&
          t.fecha_snapshot <= cierre.fecha_hasta && t.divisa_id_snapshot == cierre.divisa_id &&
          t.divisa_codigo_snapshot == cierre.divisa_codigo_snapshot && TransitosBancarios.new.vigente?(t)
      end
      return unless TransitosBancarios.new.cobertura(registros, fx: true) == snapshot

      registros
    end

    def evidencia_valida?(linea, evidencia)
      return false unless evidencia && [true, false].include?(evidencia.es_moneda_funcional_snapshot) && evidencia.divisa_id.present? &&
        evidencia.divisa_codigo_snapshot.present? && evidencia.fecha_tasa.present? && evidencia.importe_divisa.to_d.positive? && evidencia.tasa_aplicada.to_d.positive?
      return false if evidencia.es_moneda_funcional_snapshot && evidencia.tasa_aplicada.to_d != 1
      convertido = (evidencia.importe_divisa.to_d * evidencia.tasa_aplicada.to_d).round(6, BigDecimal::ROUND_HALF_UP) + (evidencia.ajuste_redondeo_funcional || 0).to_d
      importe_gl(linea).abs == convertido.round(6, BigDecimal::ROUND_HALF_UP) && importe_gl(linea).nonzero?
    end

    def calcular_efecto(inicial:, final:, flujo:)
      final - inicial - flujo
    end

    def importe_gl(linea)
      debito = (linea.valor_debito_decimal || linea.valor_debito || 0).to_d
      credito = (linea.valor_credito_decimal || linea.valor_credito || 0).to_d
      (debito - credito).round(6, BigDecimal::ROUND_HALF_UP)
    end

    def registrar(problemas, codigo, mensaje, contexto = {})
      problema = problemas[codigo] ||= { codigo: codigo, mensaje: mensaje, cantidad: 0, muestra: [] }
      problema[:cantidad] += 1
      problema[:muestra] << contexto if contexto.present? && problema[:muestra].length < 100
      problema[:muestra_truncada] = true if problema[:cantidad] > 100
    end

    def resultado(problemas, apertura_id: nil, cierres_ids: [], lineas_efecto_ids: [], cuentas_resultado_ids: [], lineas_resultado_ids: [], efecto: CERO)
      { estado: problemas.empty? ? 'conciliada' : 'bloqueada', apertura_efectivo_divisa_id: apertura_id,
        conciliaciones_bancarias_ids: cierres_ids, lineas_efecto_ids: lineas_efecto_ids, cuentas_resultado_ids: cuentas_resultado_ids,
        lineas_resultado_ids: lineas_resultado_ids,
        efecto_cambiario: problemas.empty? ? efecto : nil, bloqueos: problemas.values }
    end
  end
end
