require 'set'

module Contabilidad
  class EstadosComparativos
    class Error < StandardError; end

    def consultar(desde:, hasta:, anterior_desde:, anterior_hasta:)
      actual = rango!(desde, hasta)
      anterior = rango!(anterior_desde, anterior_hasta)
      raise Error, 'El período comparativo debe terminar antes del período actual.' unless anterior.last < actual.first

      resultados = [anterior, actual].map do |inicio, fin|
        todas_paginas(:estado_resultados, desde: inicio.iso8601, hasta: fin.iso8601)
      end
      balances = [anterior.last, actual.last].map do |fecha|
        todas_paginas(:balance_general, fecha_corte: fecha.iso8601)
      end
      inicial = todas_paginas(:balance_general, fecha_corte: (actual.first - 1).iso8601)
      patrimonio = cambios_patrimonio(actual.first, actual.last, inicial, balances.last)
      resultado = {
        filtros: { desde: actual.first, hasta: actual.last, anterior_desde: anterior.first, anterior_hasta: anterior.last },
        resultados: comparar(resultados), balance: comparar(balances), patrimonio: patrimonio,
        totales_resultados: resultados.map { |r| r[:totales] }, totales_balance: balances.map { |r| r[:totales] },
        pendientes: (resultados + balances + [inicial]).map { |r| r[:pendientes] }.compact.uniq
      }
      resultado[:oficial] = patrimonio[:conciliado] && resultado[:pendientes].all? do |p|
        %i[pendientes procesando fallidos].all? { |key| p[key].to_i.zero? }
      end
      resultado
    rescue ReportesContables::ErrorConsulta => error
      raise Error, error.message
    end

    private

    def rango!(desde, hasta)
      a, b = [desde, hasta].map { |v| Date.iso8601(v.to_s) }
      raise Error, 'El rango de fechas es inválido.' if a > b
      [a, b]
    rescue Date::Error, ArgumentError
      raise Error, 'Indique fechas válidas en formato YYYY-MM-DD.'
    end

    def todas_paginas(metodo, filtros)
      servicio = ReportesContables.new
      primera = servicio.public_send(metodo, filtros.merge(page: 1, per_page: 250).with_indifferent_access)
      filas = primera[:filas].dup
      (2..primera[:paginacion][:total_paginas]).each do |pagina|
        filas.concat(servicio.public_send(metodo, filtros.merge(page: pagina, per_page: 250).with_indifferent_access)[:filas])
      end
      { filas: filas, totales: primera[:totales], pendientes: primera[:asientos_pendientes_fallidos] }
    end

    def comparar(reportes)
      filas = {}
      reportes.each_with_index do |reporte, indice|
        reporte[:filas].each do |fila|
          clave = [fila[:categoria], fila.dig(:cuenta, :id)]
          registro = (filas[clave] ||= { categoria: fila[:categoria], cuenta: fila[:cuenta],
            descripcion: fila[:descripcion], anterior: '0.0', actual: '0.0' })
          registro[indice.zero? ? :anterior : :actual] = fila[:importe]
        end
      end
      filas.values.sort_by { |f| [f[:categoria], f.dig(:cuenta, :codigo).to_s] }
    end

    def cambios_patrimonio(desde, hasta, inicial, final)
      cuentas = CuentaContable.all.index_by(&:id)
      clasificaciones = ClasificacionFinancieraCuenta.order(:vigente_desde, :id).group_by(&:cuenta_contable_id)
      movimientos = DetalleAsientoContable.joins(:cabeza_asiento_contable, :cuenta_contable_auxiliar)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true,
          fecha_equivalente: desde.beginning_of_day..hasta.end_of_day })
        .where(cuentas_contables: { tipo: 'R', is_control: false })
        .select('detalles_asientos_contables.*', 'cabezas_asientos_contables.fecha_equivalente AS fecha_movimiento',
          'cabezas_asientos_contables.operacion_cierre_anual AS operacion_cierre')
      clas_patrimonio = ClasificacionPatrimonio.order(:vigente_desde, :id).group_by(&:cuenta_contable_id)
      filas = []
      faltantes = []
      movimientos.each do |mov|
        cuenta = cuentas.fetch(mov.cuenta_contable_auxiliar_id)
        fecha = mov.read_attribute('fecha_movimiento').to_date
        categoria = categoria_balance(cuenta, fecha, cuentas, clasificaciones)
        raise Error, "Falta clasificación de balance para #{cuenta.codigo} al #{fecha}." unless categoria
        next unless categoria == 'patrimonio'
        clas = (clas_patrimonio[cuenta.id] || []).reverse.find { |c| c.vigente_desde <= fecha }
        faltantes << { cuenta_id: cuenta.id, fecha: fecha, detalle_id: mov.id } unless clas
        filas << { detalle_id: mov.id, asiento_id: mov.cabeza_asiento_contable_id, cuenta_id: cuenta.id,
          codigo: cuenta.codigo, fecha: fecha, categoria: clas&.categoria, clasificacion_id: clas&.id,
          operacion_cierre: mov.read_attribute('operacion_cierre'),
          importe: ((mov.valor_credito || 0).to_d - (mov.valor_debito || 0).to_d).to_s('F') }
      end
      saldo = ->(reporte) { reporte[:totales].fetch(:patrimonio).to_d + reporte[:totales].fetch(:resultado_no_cerrado).to_d }
      apertura, cierre = [inicial, final].map(&saldo)
      resultado_inicial = inicial[:totales].fetch(:resultado_no_cerrado).to_d
      resultado_final = final[:totales].fetch(:resultado_no_cerrado).to_d
      variacion_resultado = resultado_final - resultado_inicial
      movimientos_total = filas.sum { |f| f[:importe].to_d }
      diferencia = cierre - apertura - movimientos_total - variacion_resultado
      { saldo_inicial: apertura.to_s('F'), saldo_final: cierre.to_s('F'),
        variacion_resultado_no_cerrado: variacion_resultado.to_s('F'),
        movimientos: filas, sin_clasificar: faltantes, diferencia: diferencia.to_s('F'),
        conciliado: diferencia.zero? && faltantes.empty? }
    end

    def categoria_balance(cuenta, fecha, cuentas, clasificaciones)
      visitados = Set.new
      while cuenta
        raise Error, 'La jerarquía de cuentas contiene un ciclo.' unless visitados.add?(cuenta.id)
        registro = (clasificaciones[cuenta.id] || []).reverse.find { |c| c.vigente_desde <= fecha && c.balance_categoria.present? }
        return registro.balance_categoria if registro && registro.balance_categoria != 'heredar'
        cuenta = cuentas[cuenta.cuenta_control_id]
      end
      nil
    end
  end
end
