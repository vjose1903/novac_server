require 'bigdecimal'
require 'set'

module Contabilidad
  class ReportesContables
    class ErrorConsulta < StandardError; end

    MAX_PER_PAGE = 250
    DEFAULT_PER_PAGE = 100
    QUERY_KEYS = %w[periodo_fiscal_id desde hasta cuenta_contable_id entidad_type entidad_id page per_page].freeze

    def libro_mayor(params)
      filtros = normalizar_filtros!(params)
      relation = movimientos_base(filtros)
      rango = relation.where(cabezas_asientos_contables: { fecha_equivalente: filtros[:desde].beginning_of_day..filtros[:hasta].end_of_day })
      total_registros = rango.count('detalles_asientos_contables.id')
      totales = sumar(rango)
      saldo_inicial = sumar(relation.where('cabezas_asientos_contables.fecha_equivalente < ?', filtros[:desde].beginning_of_day))
      movimientos = filas_libro_mayor(relation, filtros)

      {
        filtros: serializar_filtros(filtros),
        filas: movimientos.map { |fila| serializar_fila_libro(fila) },
        totales: {
          saldo_inicial_neto: decimal(saldo_inicial[:debito] - saldo_inicial[:credito]),
          debitos: decimal(totales[:debito]),
          creditos: decimal(totales[:credito]),
          saldo_final_neto: decimal(saldo_inicial[:debito] - saldo_inicial[:credito] + totales[:debito] - totales[:credito])
        },
        paginacion: metadata_paginacion(total_registros, filtros),
        asientos_pendientes_fallidos: metadatos_pendientes_fallidos(filtros)
      }
    end

    def balanza_comprobacion(params)
      filtros = normalizar_filtros!(params)
      relation = movimientos_base(filtros)
      anterior = relation.where('cabezas_asientos_contables.fecha_equivalente < ?', filtros[:desde].beginning_of_day)
      en_periodo = relation.where(cabezas_asientos_contables: { fecha_equivalente: filtros[:desde].beginning_of_day..filtros[:hasta].end_of_day })

      debito_sql = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credito_sql = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      cuentas_relation = agregados_por_cuenta(relation).having(
        "SUM(#{debito_sql} - #{credito_sql}) <> 0 OR SUM(CASE WHEN cabezas_asientos_contables.fecha_equivalente >= ? THEN #{debito_sql} + #{credito_sql} ELSE 0 END) > 0",
        filtros[:desde].beginning_of_day
      )
      total_registros_sql = cuentas_relation.except(:order).reselect('cuentas_contables.id').to_sql
      total_registros = CuentaContable.connection.select_value("SELECT COUNT(*) FROM (#{total_registros_sql}) AS cuentas_balanza").to_i
      cuentas_pagina = cuentas_relation.limit(filtros[:per_page]).offset(filtros[:offset]).to_a
      ids_pagina = cuentas_pagina.map(&:cuenta_contable_auxiliar_id)
      saldos_anteriores = agregados_por_cuenta(anterior.where(cuentas_contables: { id: ids_pagina }))
        .index_by { |fila| fila.cuenta_contable_auxiliar_id }
      movimientos_periodo = agregados_por_cuenta(en_periodo.where(cuentas_contables: { id: ids_pagina }))
        .index_by { |fila| fila.cuenta_contable_auxiliar_id }
      filas = cuentas_pagina.map do |cuenta|
        inicial = saldos_anteriores[cuenta.cuenta_contable_auxiliar_id]
        actividad = movimientos_periodo[cuenta.cuenta_contable_auxiliar_id]
        inicial_debito = inicial&.debitos.to_d || 0.to_d
        inicial_credito = inicial&.creditos.to_d || 0.to_d
        debitos = actividad&.debitos.to_d || 0.to_d
        creditos = actividad&.creditos.to_d || 0.to_d
        saldo_inicial = inicial_debito - inicial_credito
        saldo_final = saldo_inicial + debitos - creditos
        {
          cuenta: serializar_cuenta(cuenta),
          saldo_inicial_deudor: decimal([saldo_inicial, 0.to_d].max),
          saldo_inicial_acreedor: decimal([-saldo_inicial, 0.to_d].max),
          debitos: decimal(debitos),
          creditos: decimal(creditos),
          saldo_final_deudor: decimal([saldo_final, 0.to_d].max),
          saldo_final_acreedor: decimal([-saldo_final, 0.to_d].max)
        }
      end

      total_periodo = sumar(en_periodo)
      total_debitos = total_periodo[:debito]
      total_creditos = total_periodo[:credito]
      saldo_inicial_total = totales_saldos_por_cuenta(anterior)
      saldo_final_total = totales_saldos_por_cuenta(relation)

      {
        filtros: serializar_filtros(filtros),
        filas: filas,
        totales: {
          saldo_inicial_deudor: decimal(saldo_inicial_total[:deudor]),
          saldo_inicial_acreedor: decimal(saldo_inicial_total[:acreedor]),
          debitos: decimal(total_debitos),
          creditos: decimal(total_creditos),
          saldo_final_deudor: decimal(saldo_final_total[:deudor]),
          saldo_final_acreedor: decimal(saldo_final_total[:acreedor])
        },
        paginacion: metadata_paginacion(total_registros, filtros),
        asientos_pendientes_fallidos: metadatos_pendientes_fallidos(filtros)
      }
    end

    def estado_resultados(params)
      filtros = normalizar_filtros!(params)
      validar_cuenta_nominal!(filtros)
      relation = movimientos_base(filtros)
        .where(cuentas_contables: { tipo: 'N' })
        .where("cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'cierre_nominal'")
        .where("cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'reverso_nominal'")
        .where(cabezas_asientos_contables: { fecha_equivalente: filtros[:desde].beginning_of_day..filtros[:hasta].end_of_day })

      sin_fecha = movimientos_nominales_sin_fecha(filtros)
      if sin_fecha.exists?
        raise ErrorConsulta, 'Hay asientos nominales validados sin fecha equivalente. Asígneles una fecha antes de generar el Estado de Resultados.'
      end

      agrupados = movimientos_nominales_por_fecha(relation)
      ids_cuenta = agrupados.map { |fila| fila['cuenta_id'].to_i }.uniq
      cuentas = CuentaContable.all.index_by(&:id)
      ancestros_ids = ids_cuenta.flat_map { |id| ids_ancestros(id, cuentas) }.uniq
      clasificaciones = ClasificacionFinancieraCuenta.where(cuenta_contable_id: ids_cuenta + ancestros_ids)
        .order(:vigente_desde, :id).group_by(&:cuenta_contable_id)

      acumulados = {}
      agrupados.each do |fila|
        cuenta = cuentas[fila['cuenta_id'].to_i]
        fecha = fila['fecha'].to_date
        categoria = resolver_categoria_historica(cuenta, fecha, cuentas, clasificaciones)
        unless categoria
          raise ErrorConsulta, "La cuenta nominal #{cuenta.codigo} - #{cuenta.descripcion} no tiene clasificación de Estado de Resultados vigente al #{fecha.iso8601}. Configure la clasificación histórica para continuar."
        end
        validar_categoria_origen!(cuenta, categoria)

        key = [cuenta.id, categoria]
        acumulado = (acumulados[key] ||= { cuenta: cuenta, categoria: categoria, debitos: 0.to_d, creditos: 0.to_d })
        acumulado[:debitos] += fila['debitos'].to_d
        acumulado[:creditos] += fila['creditos'].to_d
      end

      filas = acumulados.values.map do |item|
        importe = importe_estado_resultados(item[:categoria], item[:debitos], item[:creditos])
        {
          cuenta: serializar_cuenta_contable(item[:cuenta], cuentas),
          categoria: item[:categoria],
          debitos: decimal(item[:debitos]),
          creditos: decimal(item[:creditos]),
          importe: decimal(importe)
        }
      end.sort_by { |fila| [fila[:categoria], fila[:cuenta][:codigo]] }

      totales_categoria = filas.group_by { |fila| fila[:categoria] }.transform_values do |items|
        items.sum { |fila| fila[:importe].to_d }
      end
      resultado = totales_categoria.fetch('ingreso', 0.to_d) - totales_categoria.fetch('contraingreso', 0.to_d) -
        totales_categoria.fetch('costo', 0.to_d) + totales_categoria.fetch('contracosto', 0.to_d) -
        totales_categoria.fetch('gasto', 0.to_d) - totales_categoria.fetch('gasto_financiero', 0.to_d) +
        totales_categoria.fetch('otros_ingresos', 0.to_d) - totales_categoria.fetch('otros_gastos', 0.to_d)

      total_registros = filas.length
      pagina = filas.slice(filtros[:offset], filtros[:per_page]) || []
      {
        filtros: serializar_filtros(filtros),
        filas: pagina,
        totales: {
          categorias: totales_categoria.transform_values { |valor| decimal(valor) },
          resultado_neto: decimal(resultado)
        },
        paginacion: metadata_paginacion(total_registros, filtros),
        asientos_pendientes_fallidos: metadatos_pendientes_fallidos(filtros)
      }
    end

    def balance_general(params)
      filtros = normalizar_filtros_balance!(params)
      fecha_corte = filtros[:fecha_corte]
      validar_fechas_balance!

      relation = DetalleAsientoContable.joins(:cabeza_asiento_contable, :cuenta_contable_auxiliar)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true })
        .where(cuentas_contables: { tipo: %w[R N], is_control: false })
        .where('cabezas_asientos_contables.fecha_equivalente <= ?', fecha_corte.end_of_day)

      debito_sql = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credito_sql = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      saldos = relation.group('cuentas_contables.id', 'cuentas_contables.tipo')
        .pluck(
          Arel.sql('cuentas_contables.id'), Arel.sql('cuentas_contables.tipo'),
          Arel.sql("COALESCE(SUM(#{debito_sql}), 0)"), Arel.sql("COALESCE(SUM(#{credito_sql}), 0)")
        )
      cuentas = CuentaContable.all.index_by(&:id)
      ids_cuentas = saldos.map(&:first)
      ancestros_ids = ids_cuentas.flat_map { |id| ids_ancestros(id, cuentas) }.uniq
      clasificaciones = ClasificacionFinancieraCuenta.where(cuenta_contable_id: ids_cuentas + ancestros_ids)
        .order(:vigente_desde, :id).group_by(&:cuenta_contable_id)

      filas = []
      saldos.each do |cuenta_id, tipo, debitos, creditos|
        next unless tipo == 'R'

        cuenta = cuentas[cuenta_id]
        debitos = debitos.to_d
        creditos = creditos.to_d
        saldo_natural = debitos - creditos
        next if saldo_natural.zero?

        categoria = resolver_categoria_balance(cuenta, fecha_corte, cuentas, clasificaciones)
        unless categoria
          raise ErrorConsulta, "La cuenta real #{cuenta.codigo} - #{cuenta.descripcion} no tiene clasificación de Balance General vigente al #{fecha_corte.iso8601}. Configure la clasificación histórica para continuar."
        end
        validar_categoria_balance_origen!(cuenta, categoria)

        importe = %w[activo contraactivo].include?(categoria) ? saldo_natural : creditos - debitos
        filas << {
          categoria: categoria, cuenta: serializar_cuenta_contable(cuenta, cuentas),
          debitos: decimal(debitos), creditos: decimal(creditos), importe: decimal(importe), es_sintetica: false
        }
      end

      nominales = saldos.select { |_cuenta_id, tipo, _debitos, _creditos| tipo == 'N' }
      resultado_no_cerrado = nominales.sum { |_id, _tipo, debitos, creditos| creditos.to_d - debitos.to_d }
      filas << {
        categoria: 'resultado_no_cerrado', cuenta: nil,
        descripcion: 'Resultado acumulado no cerrado', debitos: nil, creditos: nil,
        importe: decimal(resultado_no_cerrado), es_sintetica: true
      }

      totales_categoria = filas.reject { |fila| fila[:es_sintetica] }.group_by { |fila| fila[:categoria] }
        .transform_values { |items| items.sum { |fila| fila[:importe].to_d } }
      activos = totales_categoria.fetch('activo', 0.to_d)
      contraactivos = totales_categoria.fetch('contraactivo', 0.to_d)
      activos_netos = activos + contraactivos
      pasivos = totales_categoria.fetch('pasivo', 0.to_d)
      patrimonio = totales_categoria.fetch('patrimonio', 0.to_d)
      diferencia = (activos_netos - pasivos - patrimonio - resultado_no_cerrado).round(6, BigDecimal::ROUND_HALF_UP)
      unless diferencia.zero?
        raise ErrorConsulta, "El Balance General no cuadra al #{fecha_corte.iso8601}: la diferencia es #{decimal(diferencia)}. Revise los asientos validados, las clasificaciones y los saldos de apertura; no se generó ningún ajuste automático."
      end

      filas.sort_by! do |fila|
        orden = { 'activo' => 0, 'contraactivo' => 1, 'pasivo' => 2, 'patrimonio' => 3, 'resultado_no_cerrado' => 4 }
        [orden.fetch(fila[:categoria], 9), fila.dig(:cuenta, :codigo).to_s]
      end
      total_registros = filas.length
      pagina = filas.slice(filtros[:offset], filtros[:per_page]) || []
      metadatos_filtros = { desde: Date.new(1, 1, 1), hasta: fecha_corte }

      {
        filtros: { periodo_fiscal_id: filtros[:periodo_fiscal]&.id, fecha_corte: fecha_corte },
        filas: pagina,
        totales: {
          activos: decimal(activos), contraactivos: decimal(contraactivos), activos_netos: decimal(activos_netos),
          pasivos: decimal(pasivos), patrimonio: decimal(patrimonio),
          resultado_no_cerrado: decimal(resultado_no_cerrado), diferencia: decimal(diferencia)
        },
        paginacion: metadata_paginacion(total_registros, filtros),
        asientos_pendientes_fallidos: metadatos_pendientes_fallidos(metadatos_filtros)
      }
    end

    def estado_flujo_efectivo_diagnostico(params)
      filtros = normalizar_filtros_flujo_efectivo!(params)
      desde = filtros[:desde]
      hasta = filtros[:hasta]
      configuraciones = ::ConfiguracionFlujoEfectivo.where.not(publicada_at: nil)
        .order(vigente_desde: :asc, version: :asc).to_a
      configuracion = configuraciones.select { |item| item.vigente_desde <= desde }.max_by { |item| [item.vigente_desde, item.version] }
      cambios_en_rango = configuraciones.select { |item| item.vigente_desde > desde && item.vigente_desde <= hasta }

      bloqueos = []
      unless configuracion
        bloqueos << { codigo: 'configuracion_ausente', mensaje: 'No existe configuración de efectivo y equivalentes vigente al inicio del rango.' }
      end
      if cambios_en_rango.any?
        bloqueos << {
          codigo: 'configuracion_cambia_en_rango',
          mensaje: 'La configuración de efectivo y equivalentes cambia dentro del rango; no se presentan saldos parciales.',
          versiones: cambios_en_rango.map { |item| { id: item.id, version: item.version, vigente_desde: item.vigente_desde.iso8601 } }
        }
      end

      if configuracion
        politicas = configuracion.politicas_flujo_efectivo.index_by(&:politica)
        requeridas = PoliticaFlujoEfectivo::REQUERIDAS - (configuracion.metodo == 'directo' ? ['base_ajuste_indirecto'] : [])
        faltantes = requeridas - politicas.keys
        if configuracion.metodo.blank? || faltantes.any?
          bloqueos << {
            codigo: 'configuracion_incompleta',
            mensaje: 'La versión no tiene método y/o políticas obligatorias configuradas; no puede determinarse el tratamiento de flujos.',
            metodo: configuracion.metodo,
            politicas_faltantes: faltantes
          }
        end
        base = politicas['base_ajuste_indirecto']
        if configuracion.metodo == 'indirecto' && base && %w[resultado_antes_impuestos resultado_operativo otro_resultado].include?(base.opcion)
          bloqueos << {
            codigo: 'base_indirecta_no_calculable',
            mensaje: 'La base indirecta elegida aún no tiene cálculo verificable en el reporte de flujo; no se exponen cifras parciales.',
            opcion: base.opcion
          }
        elsif configuracion.metodo == 'indirecto' && !base
          bloqueos << { codigo: 'base_indirecta_ausente', mensaje: 'El método indirecto requiere seleccionar una base de ajuste explícita.' }
        end
      end

      miembros = configuracion&.cuentas_efectivo_configuradas&.includes(:cuenta_contable)&.to_a || []
      if configuracion && miembros.empty?
        bloqueos << {
          codigo: 'sin_cuentas_efectivo_configuradas',
          mensaje: 'La configuración vigente no contiene auxiliares de efectivo o equivalentes; no se puede preparar un Estado de Flujo de Efectivo.'
        }
      end
      cuentas_ids = miembros.map(&:cuenta_contable_id).uniq
      asientos_sin_fecha = diagnostico_asientos_sin_fecha(cuentas_ids)
      if asientos_sin_fecha[:cantidad_lineas].positive?
        bloqueos << {
          codigo: 'asientos_sin_fecha',
          mensaje: 'Hay líneas GL activas y validadas sin fecha equivalente en cuentas configuradas; no se pueden calcular los saldos del rango.',
          cantidad_lineas: asientos_sin_fecha[:cantidad_lineas],
          cantidad_asientos: asientos_sin_fecha[:cantidad_asientos],
          asientos_ids_muestra: asientos_sin_fecha[:asientos_ids_muestra],
          muestra_truncada: asientos_sin_fecha[:muestra_truncada]
        }
      end

      sin_cifras = bloqueos.any?
      saldos = sin_cifras ? {} : saldos_flujo_efectivo(cuentas_ids, desde, hasta)
      cuentas = miembros.map do |miembro|
        cuenta = miembro.cuenta_contable
        saldo = if sin_cifras
          nil
        else
          saldos[cuenta.id] || { saldo_inicial: 0.to_d, debitos: 0.to_d, creditos: 0.to_d,
            movimiento_neto: 0.to_d, saldo_final: 0.to_d, ultima_fecha: nil }
        end
        {
          cuenta: serializar_cuenta_diagnostico(cuenta),
          clasificacion: miembro.clasificacion,
          restringida: miembro.restringida,
          activa: cuenta.estado,
          tuvo_movimiento: saldo ? saldo[:ultima_fecha].present? : nil,
          debitos_movimiento: saldo && decimal(saldo[:debitos]),
          creditos_movimiento: saldo && decimal(saldo[:creditos]),
          saldo_inicial: saldo && decimal(saldo[:saldo_inicial]),
          movimiento_neto: saldo && decimal(saldo[:movimiento_neto]),
          saldo_final: saldo && decimal(saldo[:saldo_final]),
          ultima_fecha_movimiento: saldo&.dig(:ultima_fecha)&.iso8601
        }
      end

      bancos_no_incluidos = cuentas_bancarias_no_incluidas(cuentas_ids)
      advertencias = []
      miembros.each do |miembro|
        cuenta = miembro.cuenta_contable
        saldo = if sin_cifras
          nil
        else
          saldos[cuenta.id] || { saldo_inicial: 0.to_d, debitos: 0.to_d, creditos: 0.to_d,
            movimiento_neto: 0.to_d, saldo_final: 0.to_d, ultima_fecha: nil }
        end
        if miembro.restringida
          politica_restringido = politicas&.dig('efectivo_restringido')&.opcion
          mensaje_restringido = case politica_restringido
          when 'presentar_separado'
            "La cuenta #{cuenta.codigo} está marcada como restringida; permanece incluida en el total y el EFE la desglosa como información complementaria."
          when 'incluir_con_efectivo'
            "La cuenta #{cuenta.codigo} está marcada como restringida y permanece incluida en el total de efectivo y equivalentes."
          else
            "La cuenta #{cuenta.codigo} está marcada como restringida; seleccione una política compatible para calcular el EFE."
          end
          advertencias << { codigo: 'efectivo_restringido', cuenta_contable_id: cuenta.id, mensaje: mensaje_restringido }
        end
        advertencias << { codigo: 'cuenta_inactiva', cuenta_contable_id: cuenta.id,
          mensaje: "La cuenta #{cuenta.codigo} está inactiva." } unless cuenta.estado
        if saldo && saldo[:ultima_fecha].nil?
          advertencias << { codigo: 'sin_actividad', cuenta_contable_id: cuenta.id,
            mensaje: "La cuenta #{cuenta.codigo} no tuvo movimientos GL en el rango consultado." }
        end
      end
      bancos_no_incluidos.each do |item|
        advertencias << { codigo: 'cuenta_bancaria_no_incluida', cuenta_contable_id: item[:cuenta_contable][:id],
          mensaje: "La cuenta GL #{item[:cuenta_contable][:codigo]} está enlazada a una cuenta bancaria, pero no fue seleccionada en la configuración; se excluye del diagnóstico." }
      end

      {
        alcance: 'Diagnóstico de preparación basado exclusivamente en auxiliares configurados y asientos GL activos validados. No es un Estado de Flujo de Efectivo oficial; no confirma conciliación ni liquidación bancaria.',
        estado_preparacion: bloqueos.empty? ? 'disponible_para_revision' : 'bloqueado',
        preparado_para_estado_oficial: false,
        cifras_disponibles: !sin_cifras,
        filtros: { periodo_fiscal_id: filtros[:periodo_fiscal]&.id, desde: desde.iso8601, hasta: hasta.iso8601 },
        configuracion: configuracion && {
          id: configuracion.id,
          version: configuracion.version,
          vigente_desde: configuracion.vigente_desde.iso8601,
          metodo: configuracion.metodo,
          completitud_estructural: {
            completa: !bloqueos.any? { |bloqueo| %w[configuracion_incompleta sin_cuentas_efectivo_configuradas base_indirecta_no_calculable base_indirecta_ausente].include?(bloqueo[:codigo]) },
            bloqueos: bloqueos.select { |bloqueo| %w[configuracion_incompleta sin_cuentas_efectivo_configuradas base_indirecta_no_calculable base_indirecta_ausente].include?(bloqueo[:codigo]) }
          }
        },
        cobertura_rango: {
          estado: 'pendiente',
          mensaje: 'Este endpoint calcula saldos de auxiliares configurados; no valida aún que cada movimiento tenga exactamente una regla EFE aplicable.'
        },
        bloqueos: bloqueos,
        advertencias: advertencias,
        cuentas: cuentas,
        cuentas_bancarias_no_incluidas: bancos_no_incluidos,
        asientos_pendientes_fallidos: metadatos_pendientes_fallidos(filtros)
      }
    end

    def estado_flujo_efectivo_cobertura(params, incluir_datos_calculo: false)
      filtros = normalizar_filtros_flujo_efectivo!(params)
      desde = filtros[:desde]
      hasta = filtros[:hasta]
      configuraciones = ::ConfiguracionFlujoEfectivo.where.not(publicada_at: nil)
        .order(vigente_desde: :asc, version: :asc).to_a
      configuracion = configuraciones.select { |item| item.vigente_desde <= desde }
        .max_by { |item| [item.vigente_desde, item.version] }
      cambios_en_rango = configuraciones.select { |item| item.vigente_desde > desde && item.vigente_desde <= hasta }
      bloqueos = []

      unless configuracion
        bloqueos << { codigo: 'configuracion_ausente', mensaje: 'No existe configuración EFE vigente al inicio del rango.' }
      end
      if cambios_en_rango.any?
        bloqueos << {
          codigo: 'configuracion_cambia_en_rango',
          mensaje: 'La configuración EFE cambia dentro del rango; divida el rango por versión.',
          versiones: cambios_en_rango.map { |item| { id: item.id, version: item.version, vigente_desde: item.vigente_desde.iso8601 } }
        }
      end

      configuracion = ::ConfiguracionFlujoEfectivo.includes(
        cuentas_efectivo_configuradas: :cuenta_contable,
        politicas_flujo_efectivo: :cuenta_contable,
        reglas_flujo_efectivo: :cuenta_contable
      ).find(configuracion.id) if configuracion
      miembros = configuracion&.cuentas_efectivo_configuradas&.to_a || []
      politicas = configuracion&.politicas_flujo_efectivo&.index_by(&:politica) || {}
      reglas = configuracion&.reglas_flujo_efectivo&.to_a || []
      cuentas_ids = miembros.map(&:cuenta_contable_id).uniq

      if configuracion
        politica_requerida = PoliticaFlujoEfectivo::REQUERIDAS - (configuracion.metodo == 'directo' ? ['base_ajuste_indirecto'] : [])
        politicas_faltantes = politica_requerida - politicas.keys
        unless %w[directo indirecto].include?(configuracion.metodo)
          bloqueos << {
            codigo: 'metodo_no_soportado',
            mensaje: 'El método de la versión EFE no es directo ni indirecto.'
          }
        end
        if configuracion.metodo.blank? || politicas_faltantes.any?
          bloqueos << {
            codigo: 'configuracion_incompleta',
            mensaje: 'Falta seleccionar el método o una o más políticas obligatorias.',
            metodo: configuracion.metodo,
            politicas_faltantes: politicas_faltantes
          }
        end
        politicas_invalidas = politicas.values.reject do |politica|
          PoliticaFlujoEfectivo::OPCIONES.fetch(politica.politica, []).include?(politica.opcion)
        end
        if politicas_invalidas.any?
          bloqueos << {
            codigo: 'politicas_no_soportadas',
            mensaje: 'Una o más políticas guardadas no tienen una opción reconocida por el contrato EFE.',
            politicas: politicas_invalidas.map { |politica| { id: politica.id, politica: politica.politica, opcion: politica.opcion } }
          }
        end
        if cuentas_ids.empty?
          bloqueos << { codigo: 'sin_cuentas_efectivo_configuradas', mensaje: 'La versión no tiene cuentas de efectivo o equivalentes configuradas.' }
        end

        base = politicas['base_ajuste_indirecto']
        if configuracion.metodo == 'indirecto' && base.nil?
          bloqueos << { codigo: 'base_indirecta_ausente', mensaje: 'El método indirecto requiere una base explícita.' }
        elsif configuracion.metodo == 'indirecto' && base&.opcion != 'resultado_neto'
          bloqueos << { codigo: 'base_indirecta_no_calculable', mensaje: 'La única base indirecta disponible es resultado_neto.', opcion: base&.opcion }
        end

        politica_fx = politicas['moneda_extranjera']
        if politica_fx && !%w[sin_saldos_en_moneda_extranjera presentar_efecto_separado].include?(politica_fx.opcion)
          bloqueos << {
            codigo: 'politica_moneda_extranjera_no_soportada',
            mensaje: 'El tratamiento FX seleccionado aún no se calcula en el EFE; elija la confirmación explícita de ausencia de saldos en moneda extranjera o espere el módulo FX.' ,
            opcion: politica_fx.opcion
          }
        end
        if configuracion.metodo == 'indirecto' && politicas['partidas_no_monetarias']&.opcion == 'excluir_del_estado'
          bloqueos << {
            codigo: 'partidas_no_monetarias_no_soportadas',
            mensaje: 'La opción excluir_del_estado no tiene un alcance calculable ni una presentación verificable.'
          }
        end
        politica_restringido = politicas['efectivo_restringido']&.opcion
        if politica_restringido == 'excluir_del_efectivo'
          bloqueos << {
            codigo: 'efectivo_restringido_pendiente',
            mensaje: 'La opción excluir_del_efectivo aún no está soportada; seleccione presentar_separado o incluir_con_efectivo.'
          }
        elsif miembros.any?(&:restringida) && !%w[incluir_con_efectivo presentar_separado].include?(politica_restringido)
          bloqueos << {
            codigo: 'efectivo_restringido_pendiente',
            mensaje: 'El rango contiene efectivo restringido; seleccionar presentar_separado o incluir_con_efectivo. excluir_del_efectivo aún no es calculable.'
          }
        end

        legacy = reglas.select do |regla|
          regla.selector_tipo == 'evento' && (regla.plantilla_key.blank? || !regla.plantilla_version.to_i.positive?)
        end
        if legacy.any?
          bloqueos << {
            codigo: 'reglas_evento_legacy',
            mensaje: 'Hay reglas de evento sin identidad exacta de plantilla y versión; reasígnelas en un snapshot nuevo.',
            cantidad: legacy.length
          }
        end
        politica_transferencias = politicas['transferencias_propias']&.opcion
        reglas_transferencia_invalidas = reglas.select { |regla| actividad_regla_efectiva(regla, politicas) == 'transferencia_interna' }
          .reject { politica_transferencias == 'excluir_del_flujo' }
        if reglas_transferencia_invalidas.any?
          bloqueos << {
            codigo: 'reglas_transferencia_incompatibles',
            mensaje: 'Las reglas Transferencia interna requieren la política explícita excluir_del_flujo.',
            cantidad: reglas_transferencia_invalidas.length
          }
        end
        reglas_ajuste = reglas.select { |regla| regla.selector_tipo == 'cuenta_contable' }
        reglas_politica_no_resuelta = reglas.select do |regla|
          regla.politica_key.present? && !%w[operacion inversion financiamiento].include?(actividad_regla_efectiva(regla, politicas))
        end
        if reglas_politica_no_resuelta.any?
          bloqueos << {
            codigo: 'reglas_politica_clasificacion_no_resuelta',
            mensaje: 'Una regla está vinculada a una política ausente o no calculable en la misma versión.',
            cantidad: reglas_politica_no_resuelta.length,
            regla_ids: reglas_politica_no_resuelta.map(&:id).first(100),
            muestra_truncada: reglas_politica_no_resuelta.length > 100
          }
        end
        cuenta_base_indirecta_id = base&.opcion == 'otro_resultado' ? base.cuenta_contable_id : nil
        if configuracion.metodo == 'directo' && reglas_ajuste.any?
          bloqueos << {
            codigo: 'ajustes_por_cuenta_no_aplicables',
            mensaje: 'El método directo solo admite reglas de evento; las reglas por cuenta son ajustes del método indirecto.'
          }
        end
        if configuracion.metodo == 'indirecto' && reglas_ajuste.any? { |regla| regla.actividad != 'operacion' }
          bloqueos << {
            codigo: 'ajuste_indirecto_fuera_de_operacion',
            mensaje: 'Las reglas por cuenta solo pueden representar ajustes operativos; no clasifican movimientos de efectivo.'
          }
        end
        reglas_ajuste.each do |regla|
          cuenta = regla.cuenta_contable
          unless cuenta&.estado? && !cuenta.is_control && %w[R N].include?(cuenta.tipo)
            bloqueos << {
              codigo: 'cuenta_ajuste_indirecto_no_elegible',
              mensaje: 'Una regla de ajuste indirecto apunta a una cuenta inactiva, control o de tipo incompatible.',
              regla_id: regla.id,
              cuenta_contable_id: regla.cuenta_contable_id
            }
          end
          if configuracion.metodo == 'indirecto' && (
            !ReglaFlujoEfectivo::CLASES_AJUSTE.include?(regla.clase_ajuste) ||
            cuentas_ids.include?(regla.cuenta_contable_id) ||
            regla.cuenta_contable_id == cuenta_base_indirecta_id
          )
            bloqueos << {
              codigo: 'regla_ajuste_indirecto_no_elegible',
              mensaje: 'La regla por cuenta requiere clase explícita y no puede reutilizar una cuenta de efectivo configurada ni la cuenta nominal usada como base.',
              regla_id: regla.id,
              cuenta_contable_id: regla.cuenta_contable_id,
              clase_ajuste: regla.clase_ajuste
            }
          end
          if configuracion.metodo == 'indirecto' && %w[partida_no_monetaria reclasificacion_politica saldo_devengado_politica reclasificacion_no_operativa].include?(regla.clase_ajuste) && regla.cuenta_dedicada != true
            bloqueos << { codigo: 'cuenta_ajuste_no_dedicada', mensaje: 'La cuenta debe estar dedicada a la naturaleza o política declarada; las cuentas mezcladas requieren separación.', regla_id: regla.id, cuenta_contable_id: regla.cuenta_contable_id }
          end
          if configuracion.metodo == 'indirecto' && regla.clase_ajuste == 'capital_trabajo' && cuenta&.tipo != 'R'
            bloqueos << { codigo: 'clase_ajuste_tipo_incompatible', mensaje: 'Capital de trabajo requiere una cuenta real R.', regla_id: regla.id, cuenta_contable_id: regla.cuenta_contable_id }
          end
          if configuracion.metodo == 'indirecto' && regla.clase_ajuste == 'reclasificacion_politica' && cuenta&.tipo != 'N'
            bloqueos << { codigo: 'clase_ajuste_tipo_incompatible', mensaje: 'La reclasificación de políticas requiere una cuenta nominal N.', regla_id: regla.id, cuenta_contable_id: regla.cuenta_contable_id }
          end
          if configuracion.metodo == 'indirecto' && regla.clase_ajuste == 'saldo_devengado_politica' && cuenta&.tipo != 'R'
            bloqueos << { codigo: 'clase_ajuste_tipo_incompatible', mensaje: 'El saldo devengado requiere una cuenta real R.', regla_id: regla.id, cuenta_contable_id: regla.cuenta_contable_id }
          end
          if configuracion.metodo == 'indirecto' && regla.clase_ajuste == 'reclasificacion_no_operativa' && cuenta&.tipo != 'N'
            bloqueos << { codigo: 'clase_ajuste_tipo_incompatible', mensaje: 'La reclasificación no operativa requiere una cuenta nominal N.', regla_id: regla.id, cuenta_contable_id: regla.cuenta_contable_id }
          end
          if configuracion.metodo == 'indirecto'
            politica_vinculada = politicas[regla.politica_key] if regla.politica_key.present?
            ajuste_invalido = case regla.clase_ajuste
            when 'capital_trabajo', 'partida_no_monetaria'
              !%w[mantener_signo invertir_signo].include?(regla.ajuste_indirecto) || regla.politica_key.present?
            when 'reclasificacion_politica'
              regla.ajuste_indirecto.present? || politica_vinculada&.tratamiento_base != 'incluido_en_resultado'
            when 'reclasificacion_no_operativa'
              regla.ajuste_indirecto.present? || regla.politica_key.present? || !ReglaFlujoEfectivo::ACTIVIDADES_DESTINO.include?(regla.actividad_destino)
            when 'saldo_devengado_politica'
              regla.ajuste_indirecto != 'sin_ajuste' || politica_vinculada.blank? || politica_vinculada.sin_cuenta_devengada != false
            when 'sin_ajuste'
              regla.ajuste_indirecto != 'sin_ajuste' || regla.politica_key.present?
            else
              true
            end
            if ajuste_invalido
              bloqueos << { codigo: 'clase_ajuste_configuracion_incompatible', mensaje: 'La clase de ajuste, el signo y la política vinculada no forman una combinación calculable en esta versión.', regla_id: regla.id, cuenta_contable_id: regla.cuenta_contable_id }
            end
          end
        end

        if configuracion.metodo == 'indirecto'
          PoliticaFlujoEfectivo::CLASIFICABLES.each do |key|
            politica = politicas[key]
            next unless politica
            vinculadas = reglas_ajuste.select { |regla| regla.politica_key == key }
            reclasificaciones = vinculadas.select { |regla| regla.clase_ajuste == 'reclasificacion_politica' }
            devengadas = vinculadas.select { |regla| regla.clase_ajuste == 'saldo_devengado_politica' }
            if politica.tratamiento_base.blank? || politica.sin_cuenta_devengada.nil?
              bloqueos << { codigo: 'politica_intereses_dividendos_incompleta', mensaje: 'La política requiere tratamiento explícito del resultado base y declaración de cuenta devengada.', politica_key: key }
            elsif politica.tratamiento_base == 'incluido_en_resultado' && reclasificaciones.empty?
              bloqueos << { codigo: 'cuentas_resultado_politica_ausentes', mensaje: 'Faltan cuentas nominales dedicadas para revertir del resultado los intereses/dividendos incluidos.', politica_key: key }
            elsif politica.tratamiento_base == 'no_incluido_en_resultado' && reclasificaciones.any?
              bloqueos << { codigo: 'cuentas_resultado_politica_incompatibles', mensaje: 'La política declara que no afecta resultado, pero tiene cuentas nominales de reclasificación.', politica_key: key, regla_ids: reclasificaciones.map(&:id) }
            end
            if politica.tratamiento_base == 'no_incluido_en_resultado' && politica.confirma_sin_impacto_resultado != true
              bloqueos << { codigo: 'impacto_resultado_no_confirmado', mensaje: 'Confirme que la política no afectó el resultado neto y no tiene una cuenta nominal que requiera reclasificación.', politica_key: key }
            end
            if politica.sin_cuenta_devengada == false && devengadas.empty?
              bloqueos << { codigo: 'cuenta_devengada_politica_ausente', mensaje: 'Declare cuentas reales dedicadas por cobrar/pagar o confirme que no existe una cuenta devengada.', politica_key: key }
            elsif politica.sin_cuenta_devengada == true && devengadas.any?
              bloqueos << { codigo: 'cuenta_devengada_politica_incompatible', mensaje: 'La política declara no tener cuenta devengada, pero hay cuentas vinculadas.', politica_key: key, regla_ids: devengadas.map(&:id) }
            end
          end
          reglas_sin_clase = reglas_ajuste.select { |regla| regla.clase_ajuste.blank? }
          if reglas_sin_clase.any?
            bloqueos << { codigo: 'reglas_ajuste_indirecto_legacy', mensaje: 'Hay reglas por cuenta sin clase explícita; reasígnelas en un snapshot nuevo.', cantidad: reglas_sin_clase.length, regla_ids: reglas_sin_clase.map(&:id).first(100), muestra_truncada: reglas_sin_clase.length > 100 }
          end
        end
      end

      movimientos_cuentas_ajuste = configuracion&.metodo == 'indirecto' ? movimientos_cuentas_ajuste_efe(cuentas_ids, desde, hasta) : []
      if configuracion&.metodo == 'indirecto'
        reglas_por_cuenta = reglas.select { |regla| regla.selector_tipo == 'cuenta_contable' }.group_by(&:cuenta_contable_id)
        sin_clase = movimientos_cuentas_ajuste.filter_map do |movimiento|
          reglas_cuenta = reglas_por_cuenta[movimiento[:cuenta_contable_id]] || []
          next if reglas_cuenta.one? && ReglaFlujoEfectivo::CLASES_AJUSTE.include?(reglas_cuenta.first.clase_ajuste)
          movimiento
        end
        if sin_clase.any?
          bloqueos << { codigo: 'cuentas_ajuste_sin_clasificar', mensaje: 'Hay auxiliares R/N con movimiento en el rango sin una única clase explícita de ajuste indirecto.', cantidad: sin_clase.length, ids_muestra: sin_clase.first(100).map { |fila| fila[:cuenta_contable_id] }, muestra_truncada: sin_clase.length > 100 }
        end
        sin_fecha_ajustes = movimientos_ajuste_sin_fecha_efe(cuentas_ids)
        if sin_fecha_ajustes[:cantidad].positive?
          bloqueos << { codigo: 'movimientos_ajuste_sin_fecha', mensaje: 'Hay movimientos GL validados en auxiliares R/N de ajuste sin fecha equivalente; no se pueden asignar con seguridad al rango.',
            cantidad: sin_fecha_ajustes[:cantidad], ids_muestra: sin_fecha_ajustes[:ids_muestra],
            identidades_muestra: sin_fecha_ajustes[:identidades_muestra], muestra_truncada: sin_fecha_ajustes[:muestra_truncada] }
        end
      end

      asientos_sin_fecha = diagnostico_asientos_sin_fecha(cuentas_ids)
      if asientos_sin_fecha[:cantidad_lineas].positive?
        bloqueos << {
          codigo: 'asientos_sin_fecha',
          mensaje: 'Hay líneas GL validadas en cuentas de efectivo sin fecha equivalente.',
          cantidad_lineas: asientos_sin_fecha[:cantidad_lineas],
          cantidad_asientos: asientos_sin_fecha[:cantidad_asientos],
          asientos_ids_muestra: asientos_sin_fecha[:asientos_ids_muestra],
          muestra_truncada: asientos_sin_fecha[:muestra_truncada]
        }
      end

      pendientes = metadatos_pendientes_fallidos(filtros)
      if pendientes[:pendientes].positive? || pendientes[:procesando].positive? || pendientes[:fallidos].positive?
        bloqueos << {
          codigo: 'contabilizaciones_pendientes_o_fallidas',
          mensaje: 'Hay contabilizaciones pendientes, en proceso o fallidas en el rango; no se puede confirmar cobertura del mayor.',
          pendientes: pendientes[:pendientes], procesando: pendientes[:procesando], fallidos: pendientes[:fallidos]
        }
      end

      reglas_por_identidad = reglas.select { |regla| regla.selector_tipo == 'evento' }
        .group_by { |regla| [regla.fuente, regla.evento, regla.rol, regla.plantilla_key, regla.plantilla_version] }
      lineas = cobertura_lineas_efectivo(cuentas_ids, desde, hasta)
      cobertura_moneda_extranjera = nil
      fx_efe = nil
      if politica_fx&.opcion == 'presentar_efecto_separado'
        fx_efe = Contabilidad::EfectivoFxEfe.new.evaluar(cuentas_ids: cuentas_ids, desde: desde, hasta: hasta)
        cobertura_moneda_extranjera = fx_efe.except(:efecto_cambiario, :lineas_efecto_ids, :cuentas_resultado_ids, :lineas_resultado_ids)
        bloqueos.concat(fx_efe[:bloqueos])
        if configuracion&.metodo == 'indirecto'
          cuentas_sin_ajuste_fx = fx_efe[:cuentas_resultado_ids].reject do |cuenta_id|
            reglas_cuenta = reglas.select { |regla| regla.selector_tipo == 'cuenta_contable' && regla.cuenta_contable_id == cuenta_id }
            reglas_cuenta.one? && reglas_cuenta.first.clase_ajuste == 'partida_no_monetaria' &&
              reglas_cuenta.first.ajuste_indirecto == 'mantener_signo'
          end
          if cuentas_sin_ajuste_fx.any?
            bloqueos << { codigo: 'resultado_revaluacion_fx_sin_ajuste',
              mensaje: 'En el método indirecto, configure las cuentas nominales de revaluación como partida no monetaria con mantener_signo para retirar su impacto del resultado.',
              cuentas_contables_ids: cuentas_sin_ajuste_fx }
          end
          bloqueos.concat(diagnosticar_cuentas_resultado_fx_compartidas(fx_efe, desde, hasta))
        end
      elsif politica_fx && politica_fx.opcion != 'sin_saldos_en_moneda_extranjera'
        cobertura_moneda_extranjera = diagnosticar_cobertura_moneda_extranjera(
          cuentas_ids: cuentas_ids, desde: desde, hasta: hasta
        )
        bloqueos.concat(cobertura_moneda_extranjera[:bloqueos])
      elsif politica_fx&.opcion == 'sin_saldos_en_moneda_extranjera'
        cobertura_moneda_extranjera = diagnosticar_atestacion_sin_saldos_fx(
          cuentas_ids: cuentas_ids, desde: desde, hasta: hasta
        )
        bloqueos.concat(cobertura_moneda_extranjera[:bloqueos])
      end
      if politica_fx&.opcion == 'sin_saldos_en_moneda_extranjera'
        cuentas_bancarias_extranjeras = CuentaBancaria.includes(:divisa)
          .where(cuenta_contable_id: cuentas_ids).to_a.select { |banco| !banco.divisa&.is_principal }
        cuentas_bancarias_extranjeras = cuentas_bancarias_extranjeras_con_movimiento(
          cuentas_bancarias_extranjeras, cuentas_ids, desde, hasta
        )
        if cuentas_bancarias_extranjeras.any?
          bloqueos << {
            codigo: 'efectivo_bancario_en_moneda_extranjera',
            mensaje: 'La atestación de ausencia de efectivo extranjero contradice cuentas de efectivo configuradas vinculadas a bancos en una divisa distinta de la moneda funcional.',
            cantidad: cuentas_bancarias_extranjeras.length,
            cuentas_bancarias: cuentas_bancarias_extranjeras.first(100).map do |banco|
              { cuenta_bancaria_id: banco.id,
                cuentas_contables_ids: [banco.cuenta_contable_id, banco.cuenta_contable_prima_id].compact & cuentas_ids,
                divisa_id: banco.divisa_id }
            end,
            muestra_truncada: cuentas_bancarias_extranjeras.length > 100
          }
        end
      end
      eventos_manuales_por_detalle = eventos_clasificacion_manual_efe(lineas.map { |linea| linea[:detalle_id] })
      movimientos_sin_regla = []
      lineas_cubiertas = []
      por_actividad = Hash.new(0)
      lineas_efecto = (fx_efe&.fetch(:lineas_efecto_ids, []) || []).to_set
      lineas.each do |linea|
        # Una revaluación verificada cambia el valor del efectivo, no representa un flujo.
        next if lineas_efecto.include?(linea[:detalle_id])

        if linea[:tipo_asiento] == AsientoContable.manual
          evento_manual = eventos_manuales_por_detalle[linea[:detalle_id]]&.last
          regla_manual = evento_manual&.regla_flujo_efectivo if evento_manual&.clasificacion_activa?
          motivo_manual = if linea[:contabilizacion_automatica_id].present?
            'asiento_manual_con_contabilizacion_automatica'
          elsif !evento_manual&.clasificacion_activa?
            'clasificacion_manual_ausente'
          elsif regla_manual.selector_tipo != 'manual'
            'regla_manual_invalida'
          elsif regla_manual.configuracion_flujo_efectivo_id != configuracion&.id
            'clasificacion_manual_obsoleta'
          elsif eventos_manuales_duplicados?(eventos_manuales_por_detalle[linea[:detalle_id]])
            'clasificacion_manual_duplicada'
          end
          if motivo_manual
            movimientos_sin_regla << linea.merge(motivo: motivo_manual)
            next
          end

          actividad_efectiva = actividad_regla_efectiva(regla_manual, politicas)
          linea_con_regla = linea.merge(regla_id: regla_manual.id, actividad: actividad_efectiva,
            rubro: regla_manual.rubro, politica_key: regla_manual.politica_key)
          lineas_cubiertas << linea_con_regla
          por_actividad[actividad_efectiva] += 1
          next
        end

        if eventos_manuales_por_detalle[linea[:detalle_id]]&.last&.clasificacion_activa?
          movimientos_sin_regla << linea.merge(motivo: 'clasificacion_manual_en_asiento_no_manual')
          next
        end

        identidad = [linea[:fuente], linea[:evento], linea[:rol], linea[:plantilla_key], linea[:plantilla_version]]
        reglas_aplicables = identidad.any?(&:blank?) ? [] : reglas_por_identidad.fetch(identidad, [])
        motivo = if identidad.any?(&:blank?)
          'identidad_incompleta'
        elsif reglas_aplicables.empty?
          'sin_regla_exacta'
        elsif reglas_aplicables.length > 1
          'regla_ambigua'
        end
        if motivo
          movimientos_sin_regla << linea.merge(motivo: motivo)
          next
        end

        regla = reglas_aplicables.first
        actividad_efectiva = actividad_regla_efectiva(regla, politicas)
        linea_con_regla = linea.merge(regla_id: regla.id, actividad: actividad_efectiva,
          rubro: regla.rubro, politica_key: regla.politica_key)
        lineas_cubiertas << linea_con_regla
        por_actividad[actividad_efectiva] += 1
      end

      if movimientos_sin_regla.any?
        bloqueos << {
          codigo: 'movimientos_sin_regla_exacta',
          mensaje: 'Hay movimientos GL de efectivo sin una regla automática exacta o una asignación manual inequívoca; no se infiere su actividad.',
          cantidad: movimientos_sin_regla.length,
          muestra: movimientos_sin_regla.first(100).map { |linea| serializar_movimiento_cobertura(linea) },
          muestra_truncada: movimientos_sin_regla.length > 100
        }
      end

      manuales_fuera_de_efectivo = clasificaciones_manuales_fuera_de_cuentas_efectivo(cuentas_ids, desde, hasta)
      if manuales_fuera_de_efectivo.any?
        bloqueos << {
          codigo: 'clasificacion_manual_en_cuenta_no_efectivo',
          mensaje: 'Hay clasificaciones manuales EFE vigentes en líneas cuya cuenta no pertenece a la configuración efectiva de efectivo/equivalentes.',
          cantidad: manuales_fuera_de_efectivo.length,
          muestra: manuales_fuera_de_efectivo.first(100),
          muestra_truncada: manuales_fuera_de_efectivo.length > 100
        }
      end

      transferencias = validar_transferencias_cobertura(lineas_cubiertas, reglas, politicas, cuentas_ids, desde, hasta)
      if transferencias[:invalidas].positive?
        bloqueos << {
          codigo: 'transferencias_internas_no_balanceadas',
          mensaje: 'No se encontraron ambas piernas de transferencia con identidad exacta, dentro del rango y en cuentas de efectivo configuradas que neteen cero.',
          cantidad: transferencias[:invalidas],
          origenes: transferencias[:origenes_muestra],
          muestra_truncada: transferencias[:muestra_truncada]
        }
      end
      if politicas['transferencias_propias']&.opcion == 'excluir_del_flujo'
        reversiones = validar_bundles_reversion_transferencia_efe(reglas, politicas, cuentas_ids, desde, hasta)
        if reversiones[:invalidas].positive?
          bloqueos << {
            codigo: 'reversion_transferencia_no_validable',
            mensaje: 'No se pueden excluir las reversiones de transferencias: el bundle de ambas piernas debe reconciliarse con postings originales y reversos exactos, procesados y dentro del rango correspondiente.',
            cantidad: reversiones[:invalidas],
            ids_muestra: reversiones[:muestras].flat_map { |bundle| bundle[:ids] }.uniq.first(100),
            identidades_muestra: reversiones[:muestras].flat_map { |bundle| bundle[:identidades] }.uniq.first(100),
            motivos_muestra: reversiones[:muestras].flat_map { |bundle| bundle[:errores].map { |error| error[:codigo] } }.uniq.first(100),
            muestra_truncada: reversiones[:muestra_truncada]
          }
        end
      elsif politicas['transferencias_propias']&.opcion == 'clasificar_por_regla'
        reversiones_no_soportadas = reversas_transferencia_en_rango(desde, hasta)
        if reversiones_no_soportadas.any?
          bloqueos << {
            codigo: 'reversion_transferencia_politica_no_soportada',
            mensaje: 'La exclusión validada de reversiones de transferencias solo está disponible cuando la política efectiva es excluir_del_flujo.',
            cantidad: reversiones_no_soportadas.length,
            ids_muestra: reversiones_no_soportadas.first(100).flat_map { |item| item[:ids] }.uniq.first(100),
            identidades_muestra: reversiones_no_soportadas.first(100).flat_map { |item| item[:identidades] },
            muestra_truncada: reversiones_no_soportadas.length > 100
          }
        end
      end

      advertencias = []
      advertencias << {
        codigo: 'efe_sin_calculo_financiero',
        mensaje: 'Este evaluador solo valida cobertura; no calcula importes ni prepara un Estado de Flujo de Efectivo oficial.'
      }
      advertencias << { codigo: 'rango_sin_movimientos', mensaje: 'No hay movimientos GL en cuentas de efectivo configuradas en el rango.' } if lineas.empty? && cuentas_ids.any?

      estado = bloqueos.any? ? 'bloqueada' : 'cobertura_completa_pendiente_calculo'
      reglas_serializadas = reglas.sort_by { |regla| [regla.orden, regla.id] }.map do |regla|
        {
          id: regla.id, configuracion_flujo_efectivo_id: regla.configuracion_flujo_efectivo_id,
          selector_tipo: regla.selector_tipo, fuente: regla.fuente, evento: regla.evento,
          rol: regla.rol, plantilla_key: regla.plantilla_key, plantilla_version: regla.plantilla_version,
          cuenta_contable_id: regla.cuenta_contable_id, actividad: regla.actividad,
          actividad_efectiva: actividad_regla_efectiva(regla, politicas), politica_key: regla.politica_key,
          clase_ajuste: regla.clase_ajuste, cuenta_dedicada: regla.cuenta_dedicada,
          actividad_destino: regla.actividad_destino,
          rubro: regla.rubro, ajuste_indirecto: regla.ajuste_indirecto, orden: regla.orden
        }
      end
      respuesta = {
        alcance: 'Evaluador read-only de cobertura de reglas EFE sobre líneas GL de efectivo; no es un Estado de Flujo de Efectivo oficial.',
        estado_cobertura: estado,
        preparado_para_estado_oficial: false,
        filtros: { periodo_fiscal_id: filtros[:periodo_fiscal]&.id, desde: desde.iso8601, hasta: hasta.iso8601 },
        configuracion: configuracion && {
          id: configuracion.id,
          version: configuracion.version,
          vigente_desde: configuracion.vigente_desde.iso8601,
          metodo: configuracion.metodo,
          cantidad_cuentas_efectivo: cuentas_ids.length,
          cantidad_politicas: politicas.length,
          politicas: politicas.values.sort_by(&:politica).map do |politica|
            { politica: politica.politica, opcion: politica.opcion, cuenta_contable_id: politica.cuenta_contable_id,
              tratamiento_base: politica.tratamiento_base, sin_cuenta_devengada: politica.sin_cuenta_devengada,
              confirma_sin_impacto_resultado: politica.confirma_sin_impacto_resultado }
          end,
          cantidad_reglas: reglas.length,
          cantidad_reglas_evento: reglas.count { |regla| regla.selector_tipo == 'evento' },
          cantidad_reglas_manuales: reglas.count { |regla| regla.selector_tipo == 'manual' },
          cantidad_ajustes_por_cuenta: reglas.count { |regla| regla.selector_tipo == 'cuenta_contable' },
          reglas: reglas_serializadas
        },
        cobertura: {
          movimientos_efectivo: lineas.length,
          revaluaciones_fx: lineas_efecto.length,
          cuentas_ajuste_con_movimiento: movimientos_cuentas_ajuste.length,
          cuentas_ajuste_clasificadas: movimientos_cuentas_ajuste.count do |movimiento|
            reglas.count { |regla| regla.selector_tipo == 'cuenta_contable' && regla.cuenta_contable_id == movimiento[:cuenta_contable_id] && ReglaFlujoEfectivo::CLASES_AJUSTE.include?(regla.clase_ajuste) } == 1
          end,
          clasificados: lineas_cubiertas.length,
          sin_regla: movimientos_sin_regla.count { |linea| linea[:motivo] == 'sin_regla_exacta' },
          identidad_incompleta: movimientos_sin_regla.count { |linea| linea[:motivo] == 'identidad_incompleta' },
          reglas_ambiguas: movimientos_sin_regla.count { |linea| linea[:motivo] == 'regla_ambigua' },
          clasificaciones_manuales_ausentes: movimientos_sin_regla.count { |linea| linea[:motivo] == 'clasificacion_manual_ausente' },
          clasificaciones_manuales_duplicadas: movimientos_sin_regla.count { |linea| linea[:motivo] == 'clasificacion_manual_duplicada' },
          clasificaciones_manuales_obsoletas: movimientos_sin_regla.count { |linea| linea[:motivo] == 'clasificacion_manual_obsoleta' },
          clasificaciones_en_asientos_no_manuales: movimientos_sin_regla.count { |linea| linea[:motivo] == 'clasificacion_manual_en_asiento_no_manual' },
          clasificaciones_manuales_fuera_de_efectivo: manuales_fuera_de_efectivo.length,
          por_actividad: por_actividad,
          transferencias_internas_revisadas: transferencias[:revisadas],
          transferencias_internas_invalidas: transferencias[:invalidas]
        },
        cobertura_moneda_extranjera: cobertura_moneda_extranjera,
        bloqueos: bloqueos,
        advertencias: advertencias,
        asientos_pendientes_fallidos: pendientes
      }
      if incluir_datos_calculo
        respuesta[:_datos_calculo] = {
          configuracion: configuracion,
          miembros: miembros,
          cuentas_ids: cuentas_ids,
          lineas_cubiertas: lineas_cubiertas,
          movimientos_cuentas_ajuste: movimientos_cuentas_ajuste,
          reglas: reglas,
          politicas: politicas,
          efecto_cambiario: fx_efe&.fetch(:efecto_cambiario, nil) || BigDecimal('0'),
          desde: desde,
          hasta: hasta,
          bloqueos: bloqueos,
          advertencias: advertencias
        }
      end
      respuesta
    end

    def estado_flujo_efectivo(params)
      cobertura = estado_flujo_efectivo_cobertura(params, incluir_datos_calculo: true)
      datos = cobertura.delete(:_datos_calculo)
      filtros = cobertura[:filtros]
      bloqueos = cobertura[:bloqueos].map { |bloqueo| bloqueo_efe_oficial(bloqueo, filtros) }
      configuracion = datos[:configuracion]
      politicas = datos[:politicas]
      cuentas_ids = datos[:cuentas_ids]
      lineas = datos[:lineas_cubiertas]

      if politicas['efectivo_restringido']&.opcion == 'presentar_separado' &&
          configuracion&.cuentas_efectivo_configuradas&.none?(&:restringida)
        cobertura[:advertencias] = Array(cobertura[:advertencias]) + [{
          codigo: 'sin_cuentas_restringidas',
          mensaje: 'La política presentar_separado está activa, pero no hay auxiliares completos marcados como restringidos; el EFE se calcula con el total de efectivo.'
        }]
      end

      unless %w[directo indirecto].include?(configuracion&.metodo)
        bloqueos << {
          codigo: 'metodo_no_disponible',
          mensaje: 'La versión no tiene un método EFE calculable.',
          contexto: { desde: filtros[:desde], hasta: filtros[:hasta] }
        }
      end

      cuentas_bancarias_excluidas = cuentas_bancarias_con_movimiento_no_configuradas(
        cuentas_ids, datos[:desde], datos[:hasta]
      )
      cuentas_excluidas_ids = CuentaBancaria.pluck(:cuenta_contable_id, :cuenta_contable_prima_id)
        .flatten.compact.uniq - cuentas_ids
      asientos_sin_fecha_excluidos = diagnostico_asientos_sin_fecha(cuentas_excluidas_ids)
      if asientos_sin_fecha_excluidos[:cantidad_lineas].positive?
        bloqueos << {
          codigo: 'cuentas_bancarias_no_incluidas_con_asientos_sin_fecha',
          mensaje: 'Hay líneas GL sin fecha en cuentas bancarias no incluidas en la configuración de efectivo.',
          contexto: { desde: filtros[:desde], hasta: filtros[:hasta], cantidad: asientos_sin_fecha_excluidos[:cantidad_lineas],
            ids_muestra: asientos_sin_fecha_excluidos[:asientos_ids_muestra] + cuentas_excluidas_ids.first(100),
            muestra_truncada: asientos_sin_fecha_excluidos[:muestra_truncada] || cuentas_bancarias_excluidas.length > 100 }
        }
      end
      if cuentas_bancarias_excluidas.any?
        bloqueos << {
          codigo: 'cuentas_bancarias_con_movimiento_fuera_de_efectivo',
          mensaje: 'Hay cuentas bancarias con saldo o movimientos en el rango que no forman parte de las cuentas de efectivo configuradas.',
          contexto: { desde: filtros[:desde], hasta: filtros[:hasta], cantidad: cuentas_bancarias_excluidas.length,
            ids_muestra: cuentas_bancarias_excluidas.flat_map { |cuenta| [cuenta[:cuenta_contable_id], *cuenta[:cuentas_bancarias_ids]] }.uniq.first(100),
            muestra_truncada: cuentas_bancarias_excluidas.length > 100 }
        }
      end

      if bloqueos.any?
        return {
          estado: 'bloqueado', preparado_para_estado_oficial: false, metodo: configuracion&.metodo,
          filtros: filtros, resumen: nil, filas: [], composicion_efectivo: nil, bloqueos: bloqueos,
          advertencias: cobertura[:advertencias].reject { |aviso| aviso[:codigo] == 'efe_sin_calculo_financiero' },
          metadatos: metadatos_efe_oficial(cobertura, configuracion)
        }
      end

      if configuracion.metodo == 'indirecto'
        return generar_estado_flujo_efectivo_indirecto(cobertura, datos, filtros)
      end

      saldos = saldos_flujo_efectivo(cuentas_ids, datos[:desde], datos[:hasta])
      saldo_inicial = saldos.values.sum(BigDecimal('0')) { |saldo| saldo[:saldo_inicial] }
      saldo_final_mayor = saldos.values.sum(BigDecimal('0')) { |saldo| saldo[:saldo_final] }
      movimientos = Hash.new { |hash, key| hash[key] = { entradas: BigDecimal('0'), salidas: BigDecimal('0') } }
      lineas.each do |linea|
        next if linea[:actividad] == 'transferencia_interna' && politicas['transferencias_propias']&.opcion == 'excluir_del_flujo'

        neto = linea[:debito].to_d - linea[:credito].to_d
        grupo = movimientos[[linea[:actividad], linea[:rubro]]]
        if neto.positive?
          grupo[:entradas] += neto
        elsif neto.negative?
          grupo[:salidas] += neto.abs
        end
      end
      filas = movimientos.sort_by { |(actividad, rubro), _| [actividad, rubro.to_s] }.map do |(actividad, rubro), importes|
        { actividad: actividad, rubro: rubro,
          entradas: decimal(importes[:entradas]), salidas: decimal(importes[:salidas]),
          neto: decimal(importes[:entradas] - importes[:salidas]) }
      end
      flujo_neto = movimientos.values.sum(BigDecimal('0')) { |importes| importes[:entradas] - importes[:salidas] }
      efecto_cambiario = datos[:efecto_cambiario]
      saldo_final_esperado = saldo_inicial + flujo_neto + efecto_cambiario
      diferencia = (saldo_final_esperado - saldo_final_mayor).round(6, BigDecimal::ROUND_HALF_UP)

      if !diferencia.zero?
        return {
          estado: 'bloqueado', preparado_para_estado_oficial: false, metodo: 'directo',
          filtros: filtros, resumen: nil, filas: [], composicion_efectivo: nil,
          bloqueos: [{ codigo: 'conciliacion_efectivo_no_cuadra',
            mensaje: 'El saldo final esperado del EFE no coincide con el saldo final del mayor para las cuentas de efectivo configuradas.',
            contexto: { desde: filtros[:desde], hasta: filtros[:hasta], cantidad: cuentas_ids.length } }],
          advertencias: cobertura[:advertencias].reject { |aviso| aviso[:codigo] == 'efe_sin_calculo_financiero' },
          metadatos: metadatos_efe_oficial(cobertura, configuracion)
        }
      end

      resumen = {
        saldo_inicial: decimal(saldo_inicial), flujo_operacion: decimal(flujo_por_actividad(movimientos, 'operacion')),
        flujo_inversion: decimal(flujo_por_actividad(movimientos, 'inversion')),
        flujo_financiamiento: decimal(flujo_por_actividad(movimientos, 'financiamiento')),
        flujo_neto: decimal(flujo_neto), efecto_cambiario: decimal(efecto_cambiario),
        saldo_final_esperado: decimal(saldo_final_esperado), saldo_final_mayor: decimal(saldo_final_mayor),
        diferencia: decimal(diferencia)
      }
      composicion = composicion_efectivo(politicas, configuracion, saldos, saldo_inicial, saldo_final_mayor)
      if politicas['efectivo_restringido']&.opcion == 'presentar_separado' && composicion.nil?
        return {
          estado: 'bloqueado', preparado_para_estado_oficial: false, metodo: 'directo', filtros: filtros,
          resumen: nil, filas: [], composicion_efectivo: nil,
          bloqueos: [{ codigo: 'composicion_efectivo_no_calculable',
            mensaje: 'No se pudo construir el desglose informativo de efectivo restringido; no se presentan cifras parciales.' }],
          advertencias: cobertura[:advertencias].reject { |aviso| aviso[:codigo] == 'efe_sin_calculo_financiero' },
          metadatos: metadatos_efe_oficial(cobertura, configuracion)
        }
      end
      { estado: 'disponible', preparado_para_estado_oficial: true, metodo: 'directo', filtros: filtros,
        resumen: resumen, filas: filas,
        composicion_efectivo: composicion,
        bloqueos: [],
        advertencias: cobertura[:advertencias].reject { |aviso| aviso[:codigo] == 'efe_sin_calculo_financiero' },
        metadatos: metadatos_efe_oficial(cobertura, configuracion) }
    end

    private

    def diagnosticar_cuentas_resultado_fx_compartidas(fx, desde, hasta)
      cuentas = fx[:cuentas_resultado_ids]
      return [] if cuentas.empty?

      lineas = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuentas,
          cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: desde..hasta })
        .where("cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'cierre_nominal'")
        .where("cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'reverso_nominal'")
        .pluck(:id, :cuenta_contable_auxiliar_id)
      verificadas = fx[:lineas_resultado_ids].to_set
      compartidas = lineas.reject { |id, _cuenta_id| verificadas.include?(id) }
      faltantes = verificadas - lineas.map(&:first).to_set
      return [] if compartidas.empty? && faltantes.empty?

      [{ codigo: 'cuenta_revaluacion_fx_compartida',
        mensaje: 'El ajuste indirecto por cuenta incluiría otros resultados. Use auxiliares dedicados a revaluación FX o separe sus movimientos antes de publicar.',
        cuentas_contables_ids: (compartidas.map(&:last) + cuentas.select { |id| faltantes.any? }).uniq.sort,
        detalles_asiento_contable_ids: (compartidas.map(&:first) + faltantes.to_a).first(100) }]
    end

    def normalizar_filtros_flujo_efectivo!(params)
      params = params.to_h.with_indifferent_access
      extras = params.keys.map(&:to_s) - %w[periodo_fiscal_id desde hasta]
      raise ErrorConsulta, "Parámetros desconocidos: #{extras.join(', ')}." if extras.any?

      filtros = normalizar_filtros!(params.slice(:periodo_fiscal_id, :desde, :hasta))
      { periodo_fiscal: filtros[:periodo_fiscal], desde: filtros[:desde], hasta: filtros[:hasta] }
    end

    def diagnosticar_cobertura_moneda_extranjera(cuentas_ids:, desde:, hasta:)
      bloqueos = []
      ids_configurados = cuentas_ids.map(&:to_i).to_set
      bancos_fx = CuentaBancaria.includes(:divisa).to_a.select { |banco| banco.divisa && !banco.divisa.is_principal }
      bancos_fx_configurados = bancos_fx.select { |banco| ids_configurados.include?(banco.cuenta_contable_id) }
      bancos_fx_omitidos = bancos_fx.reject { |banco| ids_configurados.include?(banco.cuenta_contable_id) }
      apertura = ::AperturaEfectivoDivisa.includes(:periodo_fiscal, :configuracion_flujo_efectivo, detalles: :divisa)
        .find_by(estado: 'aprobada')

      if bancos_fx_omitidos.any?
        muestras = bancos_fx_omitidos.first(100).map do |banco|
          { cuenta_contable_id: banco.cuenta_contable_id, cuenta_bancaria_id: banco.id,
            divisa_id: banco.divisa_id, motivo: 'cuenta_bancaria_fx_no_incluida_en_efe' }
        end
        bloqueos << {
          codigo: 'cuentas_bancarias_fx_no_incluidas',
          mensaje: 'Hay cuentas bancarias en moneda extranjera fuera de la configuración EFE efectiva; su saldo y sus movimientos no se pueden conciliar.',
          cantidad: bancos_fx_omitidos.length, cuentas_muestra: muestras,
          muestra_truncada: bancos_fx_omitidos.length > 100
        }
      end

      unless apertura
        muestras = (bancos_fx_configurados.map do |banco|
          { cuenta_contable_id: banco.cuenta_contable_id, cuenta_bancaria_id: banco.id,
            divisa_id: banco.divisa_id, motivo: 'sin_posicion_inicial_aprobada' }
        end + cuentas_ids.map do |cuenta_id|
          { cuenta_contable_id: cuenta_id, cuenta_bancaria_id: nil, divisa_id: nil,
            motivo: 'no_hay_captura_de_apertura_fx_que_pruebe_la_cobertura' }
        end).uniq { |item| [item[:cuenta_contable_id], item[:divisa_id]] }
        bloqueos << {
          codigo: 'apertura_fx_ausente',
          mensaje: 'No existe una posición inicial FX aprobada; no se puede probar el saldo extranjero al inicio ni su cobertura por cuenta y divisa.',
          cantidad: muestras.length, cuentas_muestra: muestras.first(100), muestra_truncada: muestras.length > 100
        }
      end

      apertura_fecha = apertura&.periodo_fiscal&.fecha_inicio || desde
      if apertura_fecha > desde
        bloqueos << {
          codigo: 'apertura_fx_posterior_al_rango',
          mensaje: 'La posición inicial FX aprobada comienza después del rango consultado y no permite determinar su saldo inicial.',
          cantidad: 1, periodo_apertura_id: apertura.periodo_fiscal_id,
          fecha_inicio_apertura: apertura_fecha.iso8601
        }
      end

      posiciones = apertura&.detalles&.to_a || []
      pares_apertura = posiciones.map { |detalle| [detalle.cuenta_contable_id, detalle.divisa_id] }.to_set
      cuentas_apertura = posiciones.map(&:cuenta_contable_id).to_set
      cuentas_config_baseline = apertura&.configuracion_flujo_efectivo&.cuentas_efectivo_configuradas&.pluck(:cuenta_contable_id)&.to_set || Set.new
      if apertura && cuentas_config_baseline != ids_configurados
        ids_distintos = ((cuentas_config_baseline - ids_configurados) | (ids_configurados - cuentas_config_baseline)).to_a.sort
        bloqueos << {
          codigo: 'configuracion_cuentas_fx_difiere_de_apertura',
          mensaje: 'El snapshot de configuración asociado a la apertura FX y la configuración EFE efectiva no contienen el mismo conjunto de auxiliares. Se requiere igualdad de cuentas; no se exige igualdad del ID de versión.',
          cantidad: ids_distintos.length,
          cuentas_muestra: ids_distintos.first(100).map do |cuenta_id|
            { cuenta_contable_id: cuenta_id, cuenta_bancaria_id: nil, divisa_id: nil,
              motivo: cuentas_config_baseline.include?(cuenta_id) ? 'cuenta_solo_en_configuracion_baseline' : 'cuenta_solo_en_configuracion_efectiva' }
          end,
          muestra_truncada: ids_distintos.length > 100
        }
      end
      fuera_configuracion = posiciones.reject { |detalle| ids_configurados.include?(detalle.cuenta_contable_id) }
      if fuera_configuracion.any?
        muestras = fuera_configuracion.first(100).map do |detalle|
          { cuenta_contable_id: detalle.cuenta_contable_id, cuenta_bancaria_id: nil,
            divisa_id: detalle.divisa_id, motivo: 'cuenta_de_apertura_fx_no_incluida_en_configuracion_efe' }
        end
        bloqueos << {
          codigo: 'cuentas_apertura_fx_no_configuradas',
          mensaje: 'La apertura FX aprobada contiene cuentas que no pertenecen a la versión EFE efectiva del rango.',
          cantidad: fuera_configuracion.length, cuentas_muestra: muestras,
          muestra_truncada: fuera_configuracion.length > 100
        }
      end

      pares_banco_sin_apertura = bancos_fx_configurados.reject do |banco|
        pares_apertura.include?([banco.cuenta_contable_id, banco.divisa_id])
      end
      if pares_banco_sin_apertura.any?
        muestras = pares_banco_sin_apertura.first(100).map do |banco|
          { cuenta_contable_id: banco.cuenta_contable_id, cuenta_bancaria_id: banco.id,
            divisa_id: banco.divisa_id, motivo: 'falta_posicion_inicial_para_divisa_bancaria' }
        end
        bloqueos << {
          codigo: 'posicion_apertura_fx_bancaria_faltante',
          mensaje: 'Falta una posición inicial para una o más combinaciones de cuenta bancaria y divisa extranjera configuradas en EFE.',
          cantidad: pares_banco_sin_apertura.length, cuentas_muestra: muestras,
          muestra_truncada: pares_banco_sin_apertura.length > 100
        }
      end

      if apertura_fecha <= hasta
        detalles = DetalleAsientoContable.joins(:cabeza_asiento_contable)
          .includes(:evidencia_moneda_detalle_asiento, cabeza_asiento_contable: :contabilizacion_automatica)
          .where(cuenta_contable_auxiliar_id: cuentas_ids,
            cabezas_asientos_contables: { estado: true, is_validated: true,
              fecha_equivalente: apertura_fecha.beginning_of_day..hasta.end_of_day })
          .order('cabezas_asientos_contables.fecha_equivalente', 'cabezas_asientos_contables.id', 'detalles_asientos_contables.id')
          .to_a
        cuentas_fx = cuentas_apertura | bancos_fx_configurados.map(&:cuenta_contable_id).to_set
        pares_banco = bancos_fx_configurados.map { |banco| [banco.cuenta_contable_id, banco.divisa_id] }.to_set
        detalles_sin_evidencia = []
        detalles_evidencia_funcional = []
        divisas_incompatibles = []
        pares_movimiento_sin_apertura = {}
        cuentas_con_evidencia_fx = Set.new

        detalles.each do |detalle|
          evidencia = detalle.evidencia_moneda_detalle_asiento
          cuenta_id = detalle.cuenta_contable_auxiliar_id
          if evidencia.nil?
            detalles_sin_evidencia << [detalle, 'movimiento_fx_sin_evidencia_monetaria']
            next
          end

          if evidencia.es_moneda_funcional_snapshot
            detalles_evidencia_funcional << detalle
            next
          end

          cuentas_con_evidencia_fx << cuenta_id
          par = [cuenta_id, evidencia.divisa_id]
          pares_movimiento_sin_apertura[par] ||= [] unless pares_apertura.include?(par)
          pares_movimiento_sin_apertura[par] << detalle unless pares_apertura.include?(par)

          banco_par = pares_banco.find { |cuenta, _divisa| cuenta == cuenta_id }
          if banco_par && banco_par.last != evidencia.divisa_id
            divisas_incompatibles << [detalle, 'evidencia_no_coincide_con_divisa_bancaria']
          elsif pares_apertura.any? { |cuenta, _divisa| cuenta == cuenta_id } && !pares_apertura.include?(par)
            divisas_incompatibles << [detalle, 'evidencia_no_coincide_con_divisa_de_apertura']
          elsif cuentas_fx.include?(cuenta_id) && !pares_apertura.any? { |cuenta, _divisa| cuenta == cuenta_id } && !banco_par
            pares_movimiento_sin_apertura[par] ||= [detalle]
          end
        end

        cuentas_fx_identificadas = cuentas_fx | cuentas_con_evidencia_fx
        sin_evidencia = detalles_sin_evidencia.select { |detalle, _motivo| cuentas_fx_identificadas.include?(detalle.cuenta_contable_auxiliar_id) }
        detalles_evidencia_funcional.each do |detalle|
          divisas_incompatibles << [detalle, 'evidencia_funcional_en_cuenta_fx'] if cuentas_fx_identificadas.include?(detalle.cuenta_contable_auxiliar_id)
        end
        if sin_evidencia.any?
          bloqueos << {
            codigo: 'movimientos_efectivo_fx_sin_evidencia',
            mensaje: 'Hay movimientos GL validados en cuentas de efectivo FX sin snapshot de unidades, divisa y tasa; no se puede reconstruir el saldo extranjero.',
            cantidad: sin_evidencia.length,
            muestra: sin_evidencia.first(100).map { |detalle, motivo| serializar_hallazgo_fx(detalle, motivo) },
            muestra_truncada: sin_evidencia.length > 100
          }
        end

        if divisas_incompatibles.any?
          bloqueos << {
            codigo: 'evidencia_fx_divisa_incompatible',
            mensaje: 'La moneda snapshot de uno o más movimientos no coincide con el banco o la pareja cuenta/divisa aprobada para la posición inicial.',
            cantidad: divisas_incompatibles.length,
            muestra: divisas_incompatibles.first(100).map { |detalle, motivo| serializar_hallazgo_fx(detalle, motivo) },
            muestra_truncada: divisas_incompatibles.length > 100
          }
        end

        pares_sin_apertura = pares_movimiento_sin_apertura.values.flatten.uniq(&:id)
        if pares_movimiento_sin_apertura.any?
          cuentas_muestra = pares_movimiento_sin_apertura.map do |(cuenta_id, divisa_id), filas|
            { cuenta_contable_id: cuenta_id, cuenta_bancaria_id: nil, divisa_id: divisa_id,
              divisa_observada: divisa_id,
              motivo: 'divisa_observada_en_movimiento_sin_posicion_inicial_aprobada',
              detalle_asiento_contable_id: filas.first&.id,
              asiento_contable_id: filas.first&.cabeza_asiento_contable_id }
          end
          bloqueos << {
            codigo: 'posiciones_apertura_fx_faltantes',
            mensaje: 'Se encontraron movimientos en divisas extranjeras que no tienen una posición inicial aprobada para la misma cuenta y divisa.',
            cantidad: pares_movimiento_sin_apertura.length, cuentas_muestra: cuentas_muestra.first(100),
            muestra: pares_sin_apertura.first(100).map { |detalle| serializar_hallazgo_fx(detalle, 'divisa_sin_apertura_aprobada') },
            muestra_truncada: pares_movimiento_sin_apertura.length > 100
          }
        end

        cuentas_divisa_ambigua = ids_configurados - cuentas_fx_identificadas
        if cuentas_divisa_ambigua.any?
          muestras = cuentas_divisa_ambigua.to_a.sort.first(100).map do |cuenta_id|
            { cuenta_contable_id: cuenta_id, cuenta_bancaria_id: nil, divisa_id: nil,
              motivo: 'requiere_clasificacion_explicita_moneda_funcional_o_extranjera' }
          end
          bloqueos << {
            codigo: 'cuentas_efectivo_moneda_fx_ambigua',
            mensaje: 'No se puede determinar si algunos auxiliares de efectivo sin banco FX son funcionales o contienen efectivo extranjero. Defina una clasificación de moneda y una apertura verificables antes de calcular el EFE.',
            cantidad: cuentas_divisa_ambigua.length, cuentas_muestra: muestras,
            muestra_truncada: cuentas_divisa_ambigua.length > 100
          }
        end
      end

      {
        estado: bloqueos.any? ? 'bloqueada' : 'cobertura_evidencia_pendiente_de_calculo',
        apertura_efectivo_divisa_id: apertura&.id,
        fecha_inicio_apertura: apertura_fecha.iso8601,
        cantidad_posiciones_aprobadas: posiciones.length,
        bloqueos: bloqueos
      }
    end

    def diagnosticar_atestacion_sin_saldos_fx(cuentas_ids:, desde:, hasta:)
      bloqueos = []
      apertura = ::AperturaEfectivoDivisa.includes(:periodo_fiscal, detalles: :divisa)
        .find_by(estado: 'aprobada')
      posiciones_efe = apertura&.detalles&.select do |detalle|
        cuentas_ids.include?(detalle.cuenta_contable_id) && apertura.periodo_fiscal.fecha_inicio <= hasta
      end || []

      if posiciones_efe.any?
        bloqueos << {
          codigo: 'atestacion_sin_saldos_con_apertura_fx',
          mensaje: 'La atestación de ausencia de efectivo extranjero contradice una posición inicial FX aprobada en auxiliares EFE efectivos.',
          cantidad: posiciones_efe.length,
          cuentas_muestra: posiciones_efe.first(100).map do |detalle|
            { cuenta_contable_id: detalle.cuenta_contable_id, divisa_id: detalle.divisa_id,
              divisa_codigo: detalle.divisa_codigo_snapshot,
              motivo: 'posicion_inicial_fx_aprobada_en_efe' }
          end,
          muestra_truncada: posiciones_efe.length > 100
        }
      end

      movimientos_fx = DetalleAsientoContable.joins(:cabeza_asiento_contable, :evidencia_moneda_detalle_asiento)
        .includes(:evidencia_moneda_detalle_asiento, cabeza_asiento_contable: :contabilizacion_automatica)
        .where(cuenta_contable_auxiliar_id: cuentas_ids,
          cabezas_asientos_contables: { estado: true, is_validated: true,
            fecha_equivalente: desde.beginning_of_day..hasta.end_of_day },
          evidencias_moneda_detalles_asientos: { es_moneda_funcional_snapshot: false })
        .order('cabezas_asientos_contables.fecha_equivalente', 'cabezas_asientos_contables.id', 'detalles_asientos_contables.id')
        .to_a

      if movimientos_fx.any?
        bloqueos << {
          codigo: 'atestacion_sin_saldos_con_movimientos_fx',
          mensaje: 'La atestación de ausencia de efectivo extranjero contradice movimientos GL validados con evidencia de moneda extranjera en auxiliares EFE, incluidos auxiliares sin banco vinculado.',
          cantidad: movimientos_fx.length,
          muestra: movimientos_fx.first(100).map do |detalle|
            serializar_hallazgo_fx(detalle, 'evidencia_de_moneda_extranjera')
              .merge(divisa_observada: detalle.evidencia_moneda_detalle_asiento.divisa_id)
          end,
          muestra_truncada: movimientos_fx.length > 100
        }
      end

      {
        estado: bloqueos.any? ? 'bloqueada' : 'atestacion_sin_contradicciones_detectadas',
        mensaje: 'La atestación de ausencia de efectivo extranjero se verifica contra aperturas FX y movimientos GL con evidencia de divisa.',
        apertura_efectivo_divisa_id: apertura&.id,
        bloqueos: bloqueos
      }
    end

    def serializar_hallazgo_fx(detalle, motivo)
      asiento = detalle.cabeza_asiento_contable
      posting = asiento.contabilizacion_automatica
      {
        detalle_asiento_contable_id: detalle.id,
        asiento_contable_id: asiento.id,
        fecha_equivalente: asiento.fecha_equivalente&.to_date&.iso8601,
        cuenta_contable_id: detalle.cuenta_contable_auxiliar_id,
        identidad: {
          fuente: posting&.origen_type, evento: posting&.evento_key,
          rol: detalle.rol_contable, plantilla_key: posting&.plantilla_key,
          plantilla_version: posting&.plantilla_version
        },
        motivo: motivo
      }
    end

    def diagnostico_asientos_sin_fecha(cuenta_ids)
      return { cantidad_lineas: 0, cantidad_asientos: 0, asientos_ids_muestra: [], muestra_truncada: false } if cuenta_ids.empty?

      relation = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuenta_ids, cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: nil })
      cantidad_lineas = relation.count
      asientos = relation.distinct.order(:cabeza_asiento_contable_id).limit(101).pluck(:cabeza_asiento_contable_id)
      { cantidad_lineas: cantidad_lineas, cantidad_asientos: relation.distinct.count(:cabeza_asiento_contable_id),
        asientos_ids_muestra: asientos.first(100), muestra_truncada: asientos.length > 100 }
    end

    def cobertura_lineas_efectivo(cuenta_ids, desde, hasta)
      return [] if cuenta_ids.empty?

      debito = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credito = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      DetalleAsientoContable.left_joins(cabeza_asiento_contable: :contabilizacion_automatica)
        .where(cuenta_contable_auxiliar_id: cuenta_ids)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: desde..hasta })
        .order('cabezas_asientos_contables.fecha_equivalente ASC', 'cabezas_asientos_contables.id ASC', 'detalles_asientos_contables.id ASC')
        .pluck(
          'detalles_asientos_contables.id', 'cabezas_asientos_contables.id', 'cabezas_asientos_contables.fecha_equivalente',
          'cabezas_asientos_contables.tipo',
          'detalles_asientos_contables.cuenta_contable_auxiliar_id', 'detalles_asientos_contables.rol_contable',
          'contabilizaciones_automaticas.id', 'contabilizaciones_automaticas.origen_type', 'contabilizaciones_automaticas.origen_id',
          'contabilizaciones_automaticas.evento_key', 'contabilizaciones_automaticas.plantilla_key',
          'contabilizaciones_automaticas.plantilla_version', Arel.sql(debito), Arel.sql(credito)
        ).map do |detalle_id, asiento_id, fecha, tipo_asiento, cuenta_id, rol, contabilizacion_id, fuente, origen_id, evento, plantilla_key, plantilla_version, importe_debito, importe_credito|
          {
            detalle_id: detalle_id, asiento_id: asiento_id, fecha: fecha, tipo_asiento: tipo_asiento, cuenta_contable_id: cuenta_id,
            rol: rol, contabilizacion_automatica_id: contabilizacion_id, fuente: fuente, origen_id: origen_id, evento: evento,
            plantilla_key: plantilla_key, plantilla_version: plantilla_version,
            debito: importe_debito.to_d, credito: importe_credito.to_d
          }
        end
    end

    def movimientos_cuentas_ajuste_efe(cuentas_efectivo_ids, desde, hasta)
      debito = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credito = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      relation = DetalleAsientoContable.joins(:cabeza_asiento_contable, :cuenta_contable_auxiliar)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: desde.beginning_of_day..hasta.end_of_day })
        .where(cuentas_contables: { tipo: %w[R N], is_control: false })
        .where("cuentas_contables.tipo <> 'N' OR (cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'cierre_nominal' AND cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'reverso_nominal')")
      relation = relation.where.not(cuenta_contable_auxiliar_id: cuentas_efectivo_ids) if cuentas_efectivo_ids.any?
      relation.group(:cuenta_contable_auxiliar_id, 'cuentas_contables.tipo')
        .having("SUM(#{debito} + #{credito}) > 0")
        .pluck(:cuenta_contable_auxiliar_id, 'cuentas_contables.tipo', Arel.sql("SUM(#{debito})"), Arel.sql("SUM(#{credito})"))
        .map do |cuenta_id, tipo, debitos, creditos|
          { cuenta_contable_id: cuenta_id, tipo: tipo, debitos: debitos.to_d, creditos: creditos.to_d,
            movimiento_neto: debitos.to_d - creditos.to_d }
        end
    end

    def movimientos_ajuste_sin_fecha_efe(cuentas_efectivo_ids)
      relation = DetalleAsientoContable.joins(:cabeza_asiento_contable, :cuenta_contable_auxiliar)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: nil })
        .where(cuentas_contables: { tipo: %w[R N], is_control: false })
        .where("cuentas_contables.tipo <> 'N' OR (cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'cierre_nominal' AND cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'reverso_nominal')")
      relation = relation.where.not(cuenta_contable_auxiliar_id: cuentas_efectivo_ids) if cuentas_efectivo_ids.any?
      cantidad = relation.count
      muestra = relation.order('cabezas_asientos_contables.id', 'detalles_asientos_contables.id')
        .limit(101)
        .pluck('detalles_asientos_contables.id', 'cabezas_asientos_contables.id', 'cuentas_contables.id')
      {
        cantidad: cantidad,
        ids_muestra: muestra.first(100).flat_map(&:itself).uniq,
        identidades_muestra: muestra.first(100).map do |detalle_id, asiento_id, cuenta_id|
          { asiento_contable_id: asiento_id, detalle_asiento_contable_id: detalle_id,
            cuenta_contable_id: cuenta_id, origen_type: 'AsientoContable', origen_id: asiento_id }
        end,
        muestra_truncada: cantidad > 100
      }
    end

    def eventos_clasificacion_manual_efe(detalle_ids)
      return {} if detalle_ids.empty?

      EventoClasificacionManualFlujoEfectivo.where(detalle_id_snapshot: detalle_ids)
        .includes(:regla_flujo_efectivo).order(:id).group_by(&:detalle_id_snapshot)
    end

    def eventos_manuales_duplicados?(eventos)
      return false unless eventos.present?

      ultimo = eventos.last
      return false unless ultimo.accion == 'asignada'

      anteriores_activos = eventos[0...-1].reverse.take_while(&:clasificacion_activa?)
      anteriores_activos.any?
    end

    def clasificaciones_manuales_fuera_de_cuentas_efectivo(cuentas_ids, desde, hasta)
      detalles = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cabezas_asientos_contables: { tipo: AsientoContable.manual, estado: true, is_validated: true, fecha_equivalente: desde..hasta })
        .pluck('detalles_asientos_contables.id', 'detalles_asientos_contables.cabeza_asiento_contable_id',
          'detalles_asientos_contables.cuenta_contable_auxiliar_id', 'cabezas_asientos_contables.fecha_equivalente')
      return [] if detalles.empty?

      eventos_por_detalle = eventos_clasificacion_manual_efe(detalles.map(&:first))
      detalles.filter_map do |detalle_id, asiento_id, cuenta_id, fecha|
        next if cuentas_ids.include?(cuenta_id)

        evento = eventos_por_detalle[detalle_id]&.last
        next unless evento&.clasificacion_activa?

        {
          detalle_asiento_contable_id: detalle_id,
          asiento_contable_id: asiento_id,
          fecha_equivalente: fecha&.iso8601,
          cuenta_contable_id: cuenta_id,
          regla_flujo_efectivo_id: evento.regla_flujo_efectivo_id
        }
      end
    end

    def serializar_movimiento_cobertura(linea)
      {
        detalle_asiento_contable_id: linea[:detalle_id], asiento_contable_id: linea[:asiento_id],
        fecha_equivalente: linea[:fecha]&.iso8601, tipo_asiento: linea[:tipo_asiento], cuenta_contable_id: linea[:cuenta_contable_id],
        regla_flujo_efectivo_id: linea[:regla_id],
        identidad: {
          fuente: linea[:fuente], evento: linea[:evento], rol: linea[:rol],
          plantilla_key: linea[:plantilla_key], plantilla_version: linea[:plantilla_version]
        },
        motivo: linea[:motivo]
      }
    end

    def validar_bundles_reversion_transferencia_efe(reglas, politicas, cuentas_ids, desde, hasta)
      eventos_reversa = %w[transferencia_salida_reversion transferencia_entrada_reversion]
      reversas_en_rango = ReversionLiquidacionTransferencia.joins(:liquidacion_transferencia)
        .where(fecha_efectiva: desde..hasta)
        .pluck('liquidaciones_transferencias.transferencia_id')
      postings_reversa = ContabilizacionAutomatica.left_joins(:cabeza_asiento_contable)
        .where(origen_type: 'LiquidacionTransferencia', evento_key: eventos_reversa)
        .where('(contabilizaciones_automaticas.fecha BETWEEN ? AND ? OR cabezas_asientos_contables.fecha_equivalente BETWEEN ? AND ?)',
          desde, hasta, desde.beginning_of_day, hasta.end_of_day)
        .pluck(:origen_id, :id, :cabeza_asiento_contable_id)
      liquidaciones_posting = LiquidacionTransferencia.where(id: postings_reversa.map(&:first).uniq)
        .pluck(:id, :transferencia_id)
      transferencias_ids = (reversas_en_rango + liquidaciones_posting.map(&:last)).compact.uniq
      bundles = []

      postings_reversa.each do |liquidacion_id, posting_id, asiento_id|
        next if liquidaciones_posting.any? { |id, _| id.to_s == liquidacion_id.to_s }
        bundles << { ids: [liquidacion_id, posting_id, asiento_id].compact,
          identidades: [{ origen_type: 'LiquidacionTransferencia', origen_id: liquidacion_id,
            asiento_contable_id: asiento_id, contabilizacion_automatica_id: posting_id }],
          errores: [{ codigo: 'reversa_sin_liquidacion' }] }
      end

      transferencias_ids.each do |transferencia_id|
        transferencia = Transferencia.includes(:divisa).find_by(id: transferencia_id)
        liquidaciones = LiquidacionTransferencia.where(transferencia_id: transferencia_id)
          .includes(:divisa, :cuenta_bancaria, :cuenta_contable_banco, :cuenta_control_banco,
            :cuenta_contable_transito, :cuenta_control_transito, :configuracion_liquidacion_transferencia,
            :contabilizacion_automatica, :cabeza_asiento_contable,
            reversion: [:contabilizacion_automatica, :cabeza_asiento_contable])
          .order(:pierna).to_a
        errores = []
        ids = [transferencia_id]
        identidades = []
        por_pierna = liquidaciones.index_by(&:pierna)
        unless transferencia && liquidaciones.length == 2 && %w[salida entrada].all? { |pierna| por_pierna.key?(pierna) }
          errores << { codigo: 'bundle_original_incompleto' }
        end
        if transferencia && liquidaciones.length == 2 && !snapshot_transferencia_efe_valido?(transferencia, liquidaciones)
          errores << { codigo: 'snapshot_transferencia_inconsistente' }
        end

        originales = {}
        reversas = {}
        %w[salida entrada].each do |pierna|
          liquidacion = por_pierna[pierna]
          unless liquidacion
            errores << { codigo: 'liquidacion_original_ausente', pierna: pierna }
            next
          end
          ids << liquidacion.id
          original = validar_posting_liquidacion_efe(liquidacion, transferencia, nil, reglas, politicas, cuentas_ids, desde, hasta)
          errores.concat(original[:errores].map { |error| error.merge(pierna: pierna, tipo_posting: 'original') })
          originales[pierna] = original
          identidades << original[:identidad] if original[:identidad]

          reversion = liquidacion.reversion
          unless reversion
            errores << { codigo: 'reversa_ausente', pierna: pierna }
            next
          end
          ids << reversion.id
          reverso = validar_posting_liquidacion_efe(liquidacion, transferencia, reversion, reglas, politicas, cuentas_ids, desde, hasta)
          errores.concat(reverso[:errores].map { |error| error.merge(pierna: pierna, tipo_posting: 'reversa') })
          reversas[pierna] = reverso
          identidades << reverso[:identidad] if reverso[:identidad]
          ids.concat([reversion.contabilizacion_automatica_id, reversion.cabeza_asiento_contable_id])
        end

        reversas_rango = reversas.values.all? { |posting| posting[:en_rango] }
        unless reversas_rango
          errores << { codigo: 'bundle_reversa_fuera_de_rango_o_parcial' }
        end
        %w[salida entrada].each do |pierna|
          original = originales[pierna]
          reverso = reversas[pierna]
          next unless original && reverso && original[:detalles] && reverso[:detalles]
          unless detalles_reversa_espejo?(original[:detalles], reverso[:detalles])
            errores << { codigo: 'reversa_no_invierte_pierna_original', pierna: pierna }
          end
        end

        neto_reversas = reversas.values.filter_map { |posting| posting[:neto_efectivo] }
        if reversas_rango && (neto_reversas.length != 2 || !neto_reversas.sum.round(6, BigDecimal::ROUND_HALF_UP).zero?)
          errores << { codigo: 'reversas_no_compensan_efectivo' }
        end
        neto_originales = originales.values.filter_map { |posting| posting[:neto_efectivo] }
        if neto_originales.length != 2 || !neto_originales.sum.round(6, BigDecimal::ROUND_HALF_UP).zero?
          errores << { codigo: 'originales_no_compensan_efectivo' }
        end

        bundles << { ids: ids.compact.uniq, identidades: identidades.compact, errores: errores.uniq }
      end

      invalidos = bundles.select { |bundle| bundle[:errores].any? }
      { invalidas: invalidos.length, muestras: invalidos.first(100), muestra_truncada: invalidos.length > 100 }
    end

    def validar_posting_liquidacion_efe(liquidacion, transferencia, reversion, reglas, politicas, cuentas_ids, desde, hasta)
      evento_original = LiquidacionesTransferencias::EVENTOS.fetch(liquidacion.pierna)
      evento_esperado = reversion ? "#{evento_original}_reversion" : evento_original
      origen_type = reversion ? 'LiquidacionTransferencia' : 'Transferencia'
      origen_id = reversion ? liquidacion.id : liquidacion.transferencia_id
      evento_id = reversion&.contabilizacion_automatica_id || liquidacion.contabilizacion_automatica_id
      asiento_id = reversion&.cabeza_asiento_contable_id || liquidacion.cabeza_asiento_contable_id
      evento = reversion&.contabilizacion_automatica || liquidacion.contabilizacion_automatica
      asiento = reversion&.cabeza_asiento_contable || liquidacion.cabeza_asiento_contable
      fecha_evento_esperada = reversion&.fecha_efectiva || liquidacion.fecha_liquidacion
      fecha_asiento = asiento&.fecha_equivalente&.to_date
      errores = []
      fecha_valida = evento&.fecha&.to_date == fecha_evento_esperada && fecha_asiento == fecha_evento_esperada
      dentro_rango = fecha_valida && fecha_evento_esperada >= desde && fecha_evento_esperada <= hasta
      errores << { codigo: 'fecha_posting_no_coincide' } unless fecha_valida
      unless evento && evento.estado == 'procesada' && evento.procesada_historicamente? &&
          evento.origen_type == origen_type && evento.origen_id.to_s == origen_id.to_s &&
          evento.evento_key == evento_esperado && liquidacion.plantilla_key == evento_original &&
          evento.plantilla_key == evento_original &&
          evento.plantilla_version == liquidacion.plantilla_version && evento.revision == 1 &&
          PlantillaAsientoAutomatico.where(key: evento_original, version: liquidacion.plantilla_version).where.not(publicada_at: nil).exists? &&
          evento.cabeza_asiento_contable_id == asiento_id &&
          evento_id.present? && asiento_id.present? && asiento&.estado? && asiento.is_validated?
        errores << { codigo: 'posting_no_procesado_o_identidad_invalida' }
      end
      duplicados = ContabilizacionAutomatica.where(origen_type: origen_type, origen_id: origen_id, evento_key: evento_esperado).count
      errores << { codigo: 'posting_duplicado', cantidad: duplicados } unless duplicados == 1

      rol_banco = liquidacion.pierna == 'salida' ? 'banco_origen' : 'banco_destino'
      detalles = asiento ? asiento.detalles_asientos_contables.order(:id).to_a : []
      banco = detalles.select { |detalle| detalle.rol_contable == rol_banco }
      transito = detalles.select { |detalle| detalle.rol_contable == 'cuenta_transito' }
      unless detalles.length == 2 && banco.length == 1 && transito.length == 1
        errores << { codigo: 'detalles_posting_no_coinciden' }
      end
      cash = banco.first
      transit = transito.first
      # Los detalles se originan en la transferencia para el posting original y en la liquidación para la reversa.
      detalles_validos = [cash, transit].all? do |detalle|
        next false unless detalle
        detalle.origen_type == (reversion ? 'LiquidacionTransferencia' : 'Transferencia') &&
          detalle.origen_id.to_s == (reversion ? liquidacion.id : liquidacion.transferencia_id).to_s &&
          detalle.origen_detalle_type.nil? && detalle.origen_detalle_id.nil?
      end
      unless cash && transit && detalles_validos &&
          cash.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_banco_id &&
          cash.cuenta_contable_control_id == liquidacion.cuenta_control_banco_id &&
          transit.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_transito_id &&
          transit.cuenta_contable_control_id == liquidacion.cuenta_control_transito_id &&
          cash.entidad_type == 'CuentaBancaria' && cash.entidad_id.to_s == liquidacion.cuenta_bancaria_id.to_s &&
          transit.entidad_type == 'CuentaBancaria' && transit.entidad_id.to_s == liquidacion.cuenta_bancaria_id.to_s &&
          cash.tercero_type.nil? && cash.tercero_id.nil? && transit.tercero_type.nil? && transit.tercero_id.nil?
        errores << { codigo: 'snapshot_cuentas_o_dimensiones_no_coinciden' }
      end
      if transit && cuentas_ids.include?(transit.cuenta_contable_auxiliar_id)
        errores << { codigo: 'cuenta_transito_configurada_como_efectivo', cuenta_contable_id: transit.cuenta_contable_auxiliar_id }
      end

      if cash
        unless cuentas_ids.include?(cash.cuenta_contable_auxiliar_id)
          errores << { codigo: 'cuenta_efectivo_no_configurada', cuenta_contable_id: cash.cuenta_contable_auxiliar_id }
        end
        reglas_exactas = reglas.select do |regla|
          regla.selector_tipo == 'evento' &&
            [regla.fuente, regla.evento, regla.rol, regla.plantilla_key, regla.plantilla_version] ==
              [origen_type, evento_esperado, cash.rol_contable, liquidacion.plantilla_key, liquidacion.plantilla_version]
        end
        unless reglas_exactas.one? && actividad_regla_efectiva(reglas_exactas.first, politicas) == 'transferencia_interna'
          errores << { codigo: 'regla_transferencia_no_exacta', regla_ids: reglas_exactas.map(&:id) }
        end
      end

      expected_bank_id = liquidacion.pierna == 'salida' ? transferencia&.cuenta_bancaria_origen_id : transferencia&.cuenta_bancaria_destino_id
      if transferencia && (liquidacion.divisa_id != transferencia.divisa_id ||
          liquidacion.cuenta_bancaria_id != expected_bank_id || liquidacion.cuenta_bancaria&.divisa_id != liquidacion.divisa_id)
        errores << { codigo: 'divisa_snapshot_no_coincide' }
      end
      if transferencia && transferencia.monto_local.present? &&
          (liquidacion.monto_funcional.to_d - transferencia.monto_local.to_d).round(6, BigDecimal::ROUND_HALF_UP) != 0
        errores << { codigo: 'monto_funcional_no_coincide_con_transferencia' }
      end
      if cash && transit
        debito_cash = valor_detalle_efe(cash, :valor_debito)
        credito_cash = valor_detalle_efe(cash, :valor_credito)
        debito_transito = valor_detalle_efe(transit, :valor_debito)
        credito_transito = valor_detalle_efe(transit, :valor_credito)
        debito_banco_esperado = (liquidacion.pierna == 'entrada') != reversion.present?
        lado_banco = debito_banco_esperado ? debito_cash : credito_cash
        lado_transito = debito_banco_esperado ? credito_transito : debito_transito
        if (lado_banco - liquidacion.monto_funcional.to_d).round(6, BigDecimal::ROUND_HALF_UP) != 0 ||
            (lado_transito - liquidacion.monto_funcional.to_d).round(6, BigDecimal::ROUND_HALF_UP) != 0 ||
            [debito_cash, credito_cash, debito_transito, credito_transito].any?(&:negative?) ||
            (debito_cash.positive? && credito_cash.positive?) || (debito_transito.positive? && credito_transito.positive?)
          errores << { codigo: 'importes_funcionales_no_coinciden' }
        end
      end
      identidad = { origen_type: origen_type, origen_id: origen_id, evento: evento_esperado,
        contabilizacion_automatica_id: evento_id, asiento_contable_id: asiento_id,
        desde: fecha_evento_esperada&.iso8601, hasta: fecha_evento_esperada&.iso8601,
        plantilla_key: liquidacion.plantilla_key, plantilla_version: liquidacion.plantilla_version,
        rol: rol_banco, cuenta_contable_id: cash&.cuenta_contable_auxiliar_id,
        detalle_asiento_contable_id: cash&.id }
      { errores: errores, identidad: identidad, detalles: detalles.length == 2 ? { banco: cash, transito: transit } : nil,
        neto_efectivo: cash ? valor_detalle_efe(cash, :valor_debito) - valor_detalle_efe(cash, :valor_credito) : nil,
        en_rango: dentro_rango }
    end

    def valor_detalle_efe(detalle, columna)
      decimal(detalle["#{columna}_decimal"] || detalle[columna] || 0)
    end

    def snapshot_transferencia_efe_valido?(transferencia, liquidaciones)
      return false unless liquidaciones.map(&:divisa_id).uniq.one? &&
        liquidaciones.map { |item| item.monto_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP) }.uniq.one? &&
        liquidaciones.map { |item| item.monto_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) }.uniq.one? &&
        liquidaciones.map { |item| item.tasa_aplicada.to_d.round(10, BigDecimal::ROUND_HALF_UP) }.uniq.one? &&
        liquidaciones.map(&:configuracion_liquidacion_transferencia_id).uniq.one? &&
        liquidaciones.map(&:cuenta_contable_transito_id).uniq.one? &&
        liquidaciones.map(&:cuenta_control_transito_id).uniq.one? &&
        liquidaciones.map(&:politica_fecha_reversa_snapshot).uniq.one?

      liquidaciones.all? do |liquidacion|
        cuenta_banco_esperada = liquidacion.pierna == 'salida' ? transferencia.cuenta_bancaria_origen_id : transferencia.cuenta_bancaria_destino_id
        configuracion = liquidacion.configuracion_liquidacion_transferencia
        configuracion_efectiva = ConfiguracionLiquidacionTransferencia
          .where('publicada_at IS NOT NULL AND vigente_desde <= ?', liquidacion.fecha_liquidacion)
          .order(vigente_desde: :desc, version: :desc).first
        liquidacion.divisa_id == transferencia.divisa_id && liquidacion.cuenta_bancaria_id == cuenta_banco_esperada &&
          liquidacion.cuenta_bancaria&.divisa_id == transferencia.divisa_id && configuracion &&
          configuracion.id == configuracion_efectiva&.id &&
          configuracion.cuenta_contable_transito_id == liquidacion.cuenta_contable_transito_id &&
          configuracion.politica_fecha_reversa == liquidacion.politica_fecha_reversa_snapshot &&
          liquidacion.cuenta_contable_banco&.cuenta_control_id == liquidacion.cuenta_control_banco_id &&
          liquidacion.cuenta_contable_transito&.cuenta_control_id == liquidacion.cuenta_control_transito_id &&
          liquidacion.plantilla_key == LiquidacionesTransferencias::EVENTOS[liquidacion.pierna]
      end
    end

    def reversas_transferencia_en_rango(desde, hasta)
      ids_desde_auditoria = ReversionLiquidacionTransferencia.joins(:liquidacion_transferencia)
        .where(fecha_efectiva: desde..hasta)
        .pluck(:id, :liquidacion_transferencia_id, 'liquidaciones_transferencias.transferencia_id',
          :contabilizacion_automatica_id, :cabeza_asiento_contable_id)
        .map do |reversion_id, liquidacion_id, transferencia_id, posting_id, asiento_id|
          { transferencia_id: transferencia_id, ids: [reversion_id, liquidacion_id, transferencia_id, posting_id, asiento_id].compact,
            identidades: [{ origen_type: 'LiquidacionTransferencia', origen_id: liquidacion_id,
              contabilizacion_automatica_id: posting_id, asiento_contable_id: asiento_id }] }
        end
      eventos_en_rango = ContabilizacionAutomatica.left_joins(:cabeza_asiento_contable)
        .where(origen_type: 'LiquidacionTransferencia', evento_key: %w[transferencia_salida_reversion transferencia_entrada_reversion])
        .where('(contabilizaciones_automaticas.fecha BETWEEN ? AND ? OR cabezas_asientos_contables.fecha_equivalente BETWEEN ? AND ?)',
          desde, hasta, desde.beginning_of_day, hasta.end_of_day)
        .pluck(:origen_id, :id, :cabeza_asiento_contable_id, :evento_key)
      transfer_por_liquidacion = LiquidacionTransferencia.where(id: eventos_en_rango.map(&:first).uniq)
        .pluck(:id, :transferencia_id).to_h
      ids_desde_evento = eventos_en_rango.map do |liquidacion_id, posting_id, asiento_id, evento|
        { transferencia_id: transfer_por_liquidacion[liquidacion_id],
          ids: [liquidacion_id, posting_id, asiento_id, transfer_por_liquidacion[liquidacion_id]].compact,
          identidades: [{ origen_type: 'LiquidacionTransferencia', origen_id: liquidacion_id,
            evento: evento, contabilizacion_automatica_id: posting_id, asiento_contable_id: asiento_id }] }
      end
      (ids_desde_auditoria + ids_desde_evento).group_by do |item|
        item[:transferencia_id] || [:huerfana, item[:identidades].first[:origen_id]]
      end.map do |_transferencia_id, items|
        { ids: items.flat_map { |item| item[:ids] }.uniq,
          identidades: items.flat_map { |item| item[:identidades] }.uniq }
      end
    end

    def detalles_reversa_espejo?(originales, reversas)
      return false unless originales.keys.sort == reversas.keys.sort
      originales.all? do |rol, original|
        reverso = reversas[rol]
        next false unless reverso
        original.cuenta_contable_auxiliar_id == reverso.cuenta_contable_auxiliar_id &&
          original.cuenta_contable_control_id == reverso.cuenta_contable_control_id &&
          original.rol_contable == reverso.rol_contable &&
          original.entidad_type == reverso.entidad_type && original.entidad_id.to_s == reverso.entidad_id.to_s &&
          original.tercero_type == reverso.tercero_type && original.tercero_id.to_s == reverso.tercero_id.to_s &&
          original.cuenta_comun == reverso.cuenta_comun && original.forma_pago == reverso.forma_pago &&
          original.origen_detalle_type == reverso.origen_detalle_type && original.origen_detalle_id.to_s == reverso.origen_detalle_id.to_s &&
          (valor_detalle_efe(original, :valor_debito) - valor_detalle_efe(reverso, :valor_credito)).round(6, BigDecimal::ROUND_HALF_UP).zero? &&
          (valor_detalle_efe(original, :valor_credito) - valor_detalle_efe(reverso, :valor_debito)).round(6, BigDecimal::ROUND_HALF_UP).zero?
      end
    end

    def validar_transferencias_cobertura(lineas_cubiertas, reglas, politicas, cuentas_ids, desde, hasta)
      eventos_y_roles = {
        'transferencia_salida' => 'banco_origen',
        'transferencia_entrada' => 'banco_destino'
      }
      reglas_internas = reglas.select do |regla|
        regla.selector_tipo == 'evento' && regla.fuente == 'Transferencia' && eventos_y_roles.key?(regla.evento) &&
          actividad_regla_efectiva(regla, politicas) == 'transferencia_interna'
      end
      selectores = reglas_internas.map { |regla| [regla.fuente, regla.evento] }.uniq
      candidatos = selectores.flat_map do |fuente, evento|
        ContabilizacionAutomatica.where(origen_type: fuente, evento_key: evento, fecha: desde..hasta)
          .distinct.pluck(:origen_type, :origen_id)
      end.uniq
      origenes_no_soportados = lineas_cubiertas.select do |linea|
        reversa_transferencia_soportada = linea[:fuente] == 'LiquidacionTransferencia' &&
          %w[transferencia_salida_reversion transferencia_entrada_reversion].include?(linea[:evento])
        linea[:actividad] == 'transferencia_interna' && !eventos_y_roles.key?(linea[:evento]) &&
          !reversa_transferencia_soportada
      end.map { |linea| [linea[:fuente], linea[:origen_id]] }.uniq

      evaluaciones = (candidatos + origenes_no_soportados).uniq.map do |fuente, origen_id|
        errores = []
        registros = ContabilizacionAutomatica.where(origen_type: fuente, origen_id: origen_id,
          evento_key: eventos_y_roles.keys).includes(:cabeza_asiento_contable).to_a
        importes_firmados = []
        identidades_evento = []

        unless fuente == 'Transferencia'
          errores << { codigo: 'origen_transferencia_no_soportado' }
        end

        eventos_y_roles.each do |evento, rol_efectivo|
          registros_evento = registros.select { |registro| registro.evento_key == evento }
          if registros_evento.empty?
            errores << { codigo: 'pierna_ausente', evento: evento }
            next
          elsif registros_evento.length != 1
            errores << { codigo: 'pierna_ambigua', evento: evento, contabilizaciones_automaticas_ids: registros_evento.map(&:id) }
            next
          end

          registro = registros_evento.first
          asiento = registro.cabeza_asiento_contable
          fecha_asiento = asiento&.fecha_equivalente&.to_date
          dentro_rango = registro.fecha.present? && registro.fecha >= desde && registro.fecha <= hasta &&
            fecha_asiento.present? && fecha_asiento >= desde && fecha_asiento <= hasta
          unless dentro_rango
            errores << {
              codigo: 'pierna_fuera_de_rango', evento: evento, contabilizacion_automatica_id: registro.id,
              fecha_contabilizacion: registro.fecha&.iso8601, fecha_asiento: fecha_asiento&.iso8601
            }
          end
          unless registro.estado == 'procesada' && registro.procesado_at.present? && asiento&.estado? && asiento.is_validated?
            errores << { codigo: 'pierna_no_validada', evento: evento, contabilizacion_automatica_id: registro.id, asiento_contable_id: asiento&.id }
          end

          detalles = asiento ? asiento.detalles_asientos_contables.where(rol_contable: rol_efectivo).to_a : []
          if detalles.length != 1
            errores << { codigo: 'linea_efectivo_ausente_o_ambigua', evento: evento, asiento_contable_id: asiento&.id, rol: rol_efectivo, cantidad: detalles.length }
            next
          end

          detalle = detalles.first
          identidad = [registro.origen_type, registro.evento_key, detalle.rol_contable, registro.plantilla_key, registro.plantilla_version]
          reglas_exactas = reglas.select do |regla|
            regla.selector_tipo == 'evento' &&
              [regla.fuente, regla.evento, regla.rol, regla.plantilla_key, regla.plantilla_version] == identidad
          end
          unless reglas_exactas.length == 1 && actividad_regla_efectiva(reglas_exactas.first, politicas) == 'transferencia_interna'
            errores << { codigo: 'regla_transferencia_no_exacta', evento: evento, contabilizacion_automatica_id: registro.id, rol: rol_efectivo }
          end
          unless cuentas_ids.include?(detalle.cuenta_contable_auxiliar_id)
            errores << { codigo: 'cuenta_efectivo_no_configurada', evento: evento, contabilizacion_automatica_id: registro.id,
              asiento_contable_id: asiento&.id, detalle_asiento_contable_id: detalle.id,
              cuenta_contable_id: detalle.cuenta_contable_auxiliar_id }
          end

          identidades_evento << {
            evento: evento, contabilizacion_automatica_id: registro.id, asiento_contable_id: asiento&.id,
            detalle_asiento_contable_id: detalle.id, cuenta_contable_id: detalle.cuenta_contable_auxiliar_id,
            fecha_contabilizacion: registro.fecha&.iso8601, fecha_asiento: fecha_asiento&.iso8601,
            plantilla_key: registro.plantilla_key, plantilla_version: registro.plantilla_version, rol: detalle.rol_contable
          }
          debito = detalle[:valor_debito_decimal] || detalle[:valor_debito] || 0
          credito = detalle[:valor_credito_decimal] || detalle[:valor_credito] || 0
          importes_firmados << debito.to_d - credito.to_d
        end

        neto_cero = importes_firmados.length == eventos_y_roles.length &&
          importes_firmados.sum.round(6, BigDecimal::ROUND_HALF_UP).zero?
        errores << { codigo: 'piernas_no_netearon_cero' } unless neto_cero
        {
          origen_type: fuente, origen_id: origen_id, eventos: identidades_evento,
          errores: errores.uniq
        }
      end
      invalidas = evaluaciones.select { |evaluacion| evaluacion[:errores].any? }
      { revisadas: evaluaciones.length, invalidas: invalidas.length,
        origenes_muestra: invalidas.first(100), muestra_truncada: invalidas.length > 100 }
    end

    def saldos_flujo_efectivo(cuenta_ids, desde, hasta)
      return {} if cuenta_ids.empty?

      debit = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credit = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      net = "(#{debit} - #{credit})"
      desde_sql = CuentaContable.connection.quote(desde.beginning_of_day)
      hasta_sql = CuentaContable.connection.quote(hasta.end_of_day)
      DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuenta_ids)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true })
        .where('cabezas_asientos_contables.fecha_equivalente <= ?', hasta.end_of_day)
        .where.not(cabezas_asientos_contables: { fecha_equivalente: nil })
        .group(:cuenta_contable_auxiliar_id)
        .pluck(
          :cuenta_contable_auxiliar_id,
          Arel.sql("COALESCE(SUM(CASE WHEN cabezas_asientos_contables.fecha_equivalente < #{desde_sql} THEN #{net} ELSE 0 END), 0)"),
          Arel.sql("COALESCE(SUM(CASE WHEN cabezas_asientos_contables.fecha_equivalente BETWEEN #{desde_sql} AND #{hasta_sql} THEN #{debit} ELSE 0 END), 0)"),
          Arel.sql("COALESCE(SUM(CASE WHEN cabezas_asientos_contables.fecha_equivalente BETWEEN #{desde_sql} AND #{hasta_sql} THEN #{credit} ELSE 0 END), 0)"),
          Arel.sql("COALESCE(SUM(CASE WHEN cabezas_asientos_contables.fecha_equivalente BETWEEN #{desde_sql} AND #{hasta_sql} THEN #{net} ELSE 0 END), 0)"),
          Arel.sql("MAX(CASE WHEN cabezas_asientos_contables.fecha_equivalente BETWEEN #{desde_sql} AND #{hasta_sql} THEN cabezas_asientos_contables.fecha_equivalente END)")
        ).each_with_object({}) do |(cuenta_id, saldo_inicial, debitos, creditos, movimiento_neto, ultima_fecha), resultado|
          apertura = saldo_inicial.to_d
          movimiento = movimiento_neto.to_d
          resultado[cuenta_id] = {
            saldo_inicial: apertura, debitos: debitos.to_d, creditos: creditos.to_d,
            movimiento_neto: movimiento, saldo_final: apertura + movimiento, ultima_fecha: ultima_fecha
          }
        end
    end

    def cuentas_bancarias_extranjeras_con_movimiento(bancos, cuentas_ids, desde, hasta)
      return [] if bancos.empty?

      cuentas_cash_banco = bancos.map(&:cuenta_contable_id).compact & cuentas_ids
      saldos = saldos_flujo_efectivo(cuentas_cash_banco, desde, hasta)
      bancos.select do |banco|
        saldo = saldos[banco.cuenta_contable_id]
        saldo && [saldo[:saldo_inicial], saldo[:debitos], saldo[:creditos], saldo[:saldo_final]].any?(&:nonzero?)
      end
    end

    def cuentas_bancarias_con_movimiento_no_configuradas(cuentas_ids, desde, hasta)
      enlaces = CuentaBancaria.pluck(:id, :cuenta_contable_id, :cuenta_contable_prima_id)
        .flat_map do |banco_id, cuenta_id, cuenta_prima_id|
          [[banco_id, cuenta_id], [banco_id, cuenta_prima_id]]
        end
        .select { |_banco_id, cuenta_id| cuenta_id.present? && !cuentas_ids.include?(cuenta_id) }
      return [] if enlaces.empty?

      saldos = saldos_flujo_efectivo(enlaces.map(&:last).uniq, desde, hasta)
      relevantes = enlaces.select do |_banco_id, cuenta_id|
        saldo = saldos[cuenta_id]
        saldo && [saldo[:saldo_inicial], saldo[:debitos], saldo[:creditos], saldo[:saldo_final]].any?(&:nonzero?)
      end
      relevantes.group_by(&:last).map do |cuenta_id, enlaces_cuenta|
        { cuenta_contable_id: cuenta_id, cuentas_bancarias_ids: enlaces_cuenta.map(&:first).uniq.sort }
      end
    end

    def flujo_por_actividad(movimientos, actividad)
      movimientos.sum(BigDecimal('0')) do |(clave_actividad, _rubro), importes|
        clave_actividad == actividad ? importes[:entradas] - importes[:salidas] : BigDecimal('0')
      end
    end

    def generar_estado_flujo_efectivo_indirecto(cobertura, datos, filtros)
      configuracion = datos[:configuracion]
      politicas = datos[:politicas]
      reglas = datos[:reglas]
      cuentas_ids = datos[:cuentas_ids]
      desde = datos[:desde]
      hasta = datos[:hasta]
      begin
        resultado_neto, impactos_resultado = resultado_neto_y_impactos_por_cuenta(desde, hasta)
      rescue ErrorConsulta => error
        return { estado: 'bloqueado', preparado_para_estado_oficial: false, metodo: 'indirecto', filtros: filtros,
          resumen: nil, filas: [], composicion_efectivo: nil,
          bloqueos: [{ codigo: 'resultado_neto_no_calculable', mensaje: error.message,
            contexto: { desde: filtros[:desde], hasta: filtros[:hasta] } }],
          advertencias: cobertura[:advertencias].reject { |aviso| aviso[:codigo] == 'efe_sin_calculo_financiero' },
          metadatos: metadatos_efe_oficial(cobertura, configuracion) }
      end
      reglas_por_cuenta = reglas.select { |regla| regla.selector_tipo == 'cuenta_contable' }.index_by(&:cuenta_contable_id)
      movimientos_ajuste = Hash.new { |hash, key| hash[key] = BigDecimal('0') }
      detalles = Hash.new(BigDecimal('0'))
      detalles[["operacion", 'resultado_neto', 'Resultado neto', nil, nil, nil]] = resultado_neto

      datos[:movimientos_cuentas_ajuste].each do |movimiento|
        regla = reglas_por_cuenta[movimiento[:cuenta_contable_id]]
        next unless regla

        neto_gl = movimiento[:debitos] - movimiento[:creditos]
        importe = case regla.clase_ajuste
        when 'capital_trabajo', 'partida_no_monetaria'
          regla.ajuste_indirecto == 'mantener_signo' ? neto_gl : -neto_gl
        when 'reclasificacion_politica'
          -impactos_resultado.fetch(regla.cuenta_contable_id, BigDecimal('0'))
        when 'reclasificacion_no_operativa'
          -impactos_resultado.fetch(regla.cuenta_contable_id, BigDecimal('0'))
        else
          BigDecimal('0')
        end
        movimientos_ajuste[regla.clase_ajuste] += importe
        next if importe.zero?

        detalles[['operacion', regla.clase_ajuste, regla.rubro, regla.politica_key, regla.cuenta_contable_id, regla.actividad_destino]] += importe
      end

      datos[:lineas_cubiertas].each do |linea|
        actividad = linea[:actividad]
        next if actividad == 'transferencia_interna' && politicas['transferencias_propias']&.opcion == 'excluir_del_flujo'
        next if actividad == 'operacion' && linea[:politica_key].blank?

        neto = linea[:debito].to_d - linea[:credito].to_d
        next if neto.zero?
        componente = linea[:politica_key].present? ? 'cash_politica' : 'flujo_inversion_financiamiento'
        detalles[[actividad, componente, linea[:rubro], linea[:politica_key], linea[:cuenta_contable_id], nil]] += neto
      end

      cuentas_filas = CuentaContable.where(id: detalles.keys.filter_map { |key| key[4] }.uniq).index_by(&:id)
      filas = detalles.filter_map do |(actividad, componente, rubro, politica_key, cuenta_id, actividad_destino), neto|
        next if neto.zero?
        fila = { actividad: actividad, componente: componente, rubro: rubro, politica_key: politica_key,
          cuenta_contable_id: cuenta_id, actividad_destino: actividad_destino,
          entradas: decimal([neto, BigDecimal('0')].max), salidas: decimal([-neto, BigDecimal('0')].max), neto: decimal(neto) }
        cuenta = cuentas_filas[cuenta_id]
        fila[:cuenta_contable] = { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, label: cuenta.label } if cuenta
        fila
      end.sort_by { |fila| [fila[:actividad], fila[:componente], fila[:rubro].to_s, fila[:cuenta_contable_id].to_i] }
      flujo_operacion = filas.sum(BigDecimal('0')) { |fila| fila[:actividad] == 'operacion' ? fila[:neto].to_d : BigDecimal('0') }
      flujo_inversion = filas.sum(BigDecimal('0')) { |fila| fila[:actividad] == 'inversion' ? fila[:neto].to_d : BigDecimal('0') }
      flujo_financiamiento = filas.sum(BigDecimal('0')) { |fila| fila[:actividad] == 'financiamiento' ? fila[:neto].to_d : BigDecimal('0') }
      flujo_neto = flujo_operacion + flujo_inversion + flujo_financiamiento
      saldos = saldos_flujo_efectivo(cuentas_ids, desde, hasta)
      saldo_inicial = saldos.values.sum(BigDecimal('0')) { |saldo| saldo[:saldo_inicial] }
      saldo_final_mayor = saldos.values.sum(BigDecimal('0')) { |saldo| saldo[:saldo_final] }
      efecto_cambiario = datos[:efecto_cambiario]
      saldo_final_esperado = saldo_inicial + flujo_neto + efecto_cambiario
      diferencia = (saldo_final_esperado - saldo_final_mayor).round(6, BigDecimal::ROUND_HALF_UP)
      advertencias = cobertura[:advertencias].reject { |aviso| aviso[:codigo] == 'efe_sin_calculo_financiero' }

      if !diferencia.zero?
        return { estado: 'bloqueado', preparado_para_estado_oficial: false, metodo: 'indirecto', filtros: filtros,
          resumen: nil, filas: [], composicion_efectivo: nil,
          bloqueos: [{ codigo: 'conciliacion_efectivo_no_cuadra',
            mensaje: 'El saldo final esperado del EFE indirecto no coincide con el saldo final del mayor.',
            contexto: { desde: filtros[:desde], hasta: filtros[:hasta], cantidad: cuentas_ids.length } }],
          advertencias: advertencias, metadatos: metadatos_efe_oficial(cobertura, configuracion) }
      end

      resumen = {
        base_resultado_neto: decimal(resultado_neto),
        ajustes_partidas_no_monetarias: decimal(movimientos_ajuste['partida_no_monetaria']),
        cambios_capital_trabajo: decimal(movimientos_ajuste['capital_trabajo']),
        reclasificaciones_politicas: decimal(movimientos_ajuste['reclasificacion_politica']),
        flujo_operacion: decimal(flujo_operacion), flujo_inversion: decimal(flujo_inversion),
        flujo_financiamiento: decimal(flujo_financiamiento), flujo_neto: decimal(flujo_neto),
        reclasificaciones_no_operativas: decimal(movimientos_ajuste['reclasificacion_no_operativa']),
        saldo_inicial: decimal(saldo_inicial), efecto_cambiario: decimal(efecto_cambiario),
        saldo_final_esperado: decimal(saldo_final_esperado), saldo_final_mayor: decimal(saldo_final_mayor),
        diferencia: decimal(diferencia)
      }
      composicion = composicion_efectivo(politicas, configuracion, saldos, saldo_inicial, saldo_final_mayor)
      if politicas['efectivo_restringido']&.opcion == 'presentar_separado' && composicion.nil?
        return { estado: 'bloqueado', preparado_para_estado_oficial: false, metodo: 'indirecto', filtros: filtros,
          resumen: nil, filas: [], composicion_efectivo: nil,
          bloqueos: [{ codigo: 'composicion_efectivo_no_calculable',
            mensaje: 'No se pudo construir el desglose informativo de efectivo restringido; no se presentan cifras parciales.' }],
          advertencias: advertencias, metadatos: metadatos_efe_oficial(cobertura, configuracion) }
      end
      { estado: 'disponible', preparado_para_estado_oficial: true, metodo: 'indirecto', filtros: filtros,
        resumen: resumen, filas: filas,
        composicion_efectivo: composicion,
        bloqueos: [], advertencias: advertencias,
        metadatos: metadatos_efe_oficial(cobertura, configuracion) }
    end

    def composicion_efectivo(politicas, configuracion, saldos, saldo_inicial_total, saldo_final_total)
      return nil unless politicas['efectivo_restringido']&.opcion == 'presentar_separado'

      miembros = configuracion.cuentas_efectivo_configuradas.includes(:cuenta_contable).to_a
      miembros_restringidos = miembros.select(&:restringida).sort_by do |miembro|
        [miembro.cuenta_contable&.codigo.to_s, miembro.cuenta_contable_id]
      end
      return nil if miembros_restringidos.any? { |miembro| miembro.cuenta_contable.nil? }
      saldo_por_cuenta = saldos
      apertura_restringida = BigDecimal('0')
      cierre_restringido = BigDecimal('0')
      cuentas = miembros_restringidos.map do |miembro|
        saldo = saldo_por_cuenta[miembro.cuenta_contable_id] || {
          saldo_inicial: BigDecimal('0'), saldo_final: BigDecimal('0')
        }
        apertura = saldo[:saldo_inicial].to_d
        cierre = saldo[:saldo_final].to_d
        apertura_restringida += apertura
        cierre_restringido += cierre
        cuenta = miembro.cuenta_contable
        {
          cuenta_contable_id: cuenta.id,
          cuenta_contable: { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, label: cuenta.label },
          saldo_inicial: decimal(apertura), saldo_final: decimal(cierre)
        }
      end
      {
        incluido_en_total: true,
        es_memorando: true,
        total: { saldo_inicial: decimal(saldo_inicial_total), saldo_final: decimal(saldo_final_total) },
        restringido: { saldo_inicial: decimal(apertura_restringida), saldo_final: decimal(cierre_restringido), cuentas: cuentas },
        no_restringido: {
          saldo_inicial: decimal(saldo_inicial_total.to_d - apertura_restringida),
          saldo_final: decimal(saldo_final_total.to_d - cierre_restringido)
        }
      }
    end

    def resultado_neto_y_impactos_por_cuenta(desde, hasta)
      filtros = { desde: desde, hasta: hasta, cuenta_ids: nil, entidad_type: nil, entidad_id: nil }
      if movimientos_nominales_sin_fecha(filtros).exists?
        raise ErrorConsulta, 'Hay movimientos nominales validados sin fecha equivalente; no se puede determinar el resultado neto base del método indirecto.'
      end
      relacion = movimientos_base(filtros).where(cuentas_contables: { tipo: 'N' })
        .where("cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'cierre_nominal'")
        .where("cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'reverso_nominal'")
        .where(cabezas_asientos_contables: { fecha_equivalente: desde.beginning_of_day..hasta.end_of_day })
      agrupados = movimientos_nominales_por_fecha(relacion)
      ids = agrupados.map { |fila| fila['cuenta_id'].to_i }.uniq
      cuentas = CuentaContable.all.index_by(&:id)
      ancestros_ids = ids.flat_map { |id| ids_ancestros(id, cuentas) }.uniq
      clasificaciones = ClasificacionFinancieraCuenta.where(cuenta_contable_id: ids + ancestros_ids)
        .order(:vigente_desde, :id).group_by(&:cuenta_contable_id)
      impactos = Hash.new(BigDecimal('0'))
      agrupados.each do |fila|
        cuenta = cuentas[fila['cuenta_id'].to_i]
        categoria = resolver_categoria_historica(cuenta, fila['fecha'].to_date, cuentas, clasificaciones)
        raise ErrorConsulta, "La cuenta nominal #{cuenta.codigo} no tiene una clasificación de Estado de Resultados vigente." unless categoria
        validar_categoria_origen!(cuenta, categoria)
        importe = importe_estado_resultados(categoria, fila['debitos'].to_d, fila['creditos'].to_d)
        factor = %w[contraingreso costo gasto gasto_financiero otros_gastos].include?(categoria) ? -1 : 1
        impactos[cuenta.id] += importe * factor
      end
      [impactos.values.sum(BigDecimal('0')), impactos]
    end

    def actividad_regla_efectiva(regla, politicas)
      return regla.actividad if regla.selector_tipo == 'cuenta_contable' || regla.politica_key.blank?

      politicas[regla.politica_key]&.opcion
    end

    def metadatos_efe_oficial(cobertura, configuracion)
      { configuracion: configuracion && { id: configuracion.id, version: configuracion.version,
          vigente_desde: configuracion.vigente_desde.iso8601, metodo: configuracion.metodo },
        politica_efectivo_restringido: configuracion&.politicas_flujo_efectivo&.find { |politica| politica.politica == 'efectivo_restringido' }&.opcion,
        reglas: { cantidad: cobertura.dig(:configuracion, :cantidad_reglas) || 0,
          eventos: cobertura.dig(:configuracion, :cantidad_reglas_evento) || 0,
          manuales: cobertura.dig(:configuracion, :cantidad_reglas_manuales) || 0,
          ajustes_por_cuenta: cobertura.dig(:configuracion, :cantidad_ajustes_por_cuenta) || 0 },
        cobertura: cobertura[:cobertura],
        fuentes_fx: cobertura[:cobertura_moneda_extranjera]&.slice(:apertura_efectivo_divisa_id, :conciliaciones_bancarias_ids) }
    end

    def bloqueo_efe_oficial(bloqueo, filtros)
      detalle = bloqueo.except(:codigo, :mensaje)
      fuente_contexto = detalle[:contexto].respond_to?(:to_h) ? detalle[:contexto].to_h.symbolize_keys : {}
      contexto = { desde: filtros[:desde], hasta: filtros[:hasta] }
      cantidad = detalle[:cantidad] || detalle[:cantidad_lineas] || detalle[:cantidad_asientos] ||
        fuente_contexto[:cantidad] || fuente_contexto[:cantidad_lineas] || fuente_contexto[:cantidad_asientos]
      contexto[:cantidad] = cantidad.to_i if cantidad.present?
      ids = extraer_ids_contexto_efe(detalle).uniq.first(100)
      contexto[:ids_muestra] = ids if ids.any?
      truncado = detalle[:muestra_truncada] || detalle[:muestra_truncada_por_limite] ||
        fuente_contexto[:muestra_truncada] || fuente_contexto[:muestra_truncada_por_limite]
      contexto[:muestra_truncada] = !!truncado
      identidades = extraer_identidades_contexto_efe(detalle).uniq.first(100)
      contexto[:identidades_muestra] = identidades if identidades.any?
      motivos = detalle[:motivos_muestra] || fuente_contexto[:motivos_muestra]
      contexto[:motivos_muestra] = Array(motivos).filter_map { |motivo| motivo.to_s if motivo.present? }.uniq.first(100) if motivos.present?
      %i[configuracion_id version cuenta_contable_id cuenta_bancaria_id divisa_id asiento_contable_id detalle_asiento_contable_id contabilizacion_automatica_id origen_type origen_id].each do |clave|
        valor = detalle[clave].presence || fuente_contexto[clave]
        contexto[clave] = valor if valor.present?
      end
      { codigo: bloqueo[:codigo], mensaje: bloqueo[:mensaje], contexto: contexto }
    end

    def extraer_ids_contexto_efe(valor)
      return valor.flat_map { |elemento| extraer_ids_contexto_efe(elemento) } if valor.is_a?(Array)
      return [] unless valor.is_a?(Hash)

      valor.flat_map do |clave, contenido|
        ids = if clave.to_s.match?(/(?:_id|_ids)\z/)
          Array(contenido).filter_map { |id| Integer(id) rescue nil }
        else
          []
        end
        ids + extraer_ids_contexto_efe(contenido)
      end
    end

    def extraer_identidades_contexto_efe(valor)
      return valor.flat_map { |elemento| extraer_identidades_contexto_efe(elemento) } if valor.is_a?(Array)
      return [] unless valor.is_a?(Hash)

      identidad = valor[:identidad] || valor['identidad']
      permitidas = %w[fuente evento rol plantilla_key plantilla_version origen_type origen_id asiento_contable_id detalle_asiento_contable_id]
      propias = valor.each_with_object({}) do |(clave, contenido), resultado|
        resultado[clave.to_s] = contenido if permitidas.include?(clave.to_s) && contenido.present?
      end
      fecha_desde = valor[:fecha_equivalente] || valor['fecha_equivalente'] || valor[:fecha_contabilizacion] || valor['fecha_contabilizacion'] || valor[:fecha_efectiva] || valor['fecha_efectiva']
      fecha_hasta = valor[:fecha_asiento] || valor['fecha_asiento'] || fecha_desde
      propias['desde'] = fecha_desde.iso8601 if fecha_desde.respond_to?(:iso8601)
      propias['desde'] ||= fecha_desde.to_s if fecha_desde.present?
      propias['hasta'] = fecha_hasta.iso8601 if fecha_hasta.respond_to?(:iso8601)
      propias['hasta'] ||= fecha_hasta.to_s if fecha_hasta.present?
      identidades = []
      identidades << identidad.to_h.stringify_keys if identidad.respond_to?(:to_h) && identidad.present?
      identidades << propias if propias.any?
      identidades + valor.flat_map do |clave, contenido|
        next [] if clave.to_s == 'identidad'

        extraer_identidades_contexto_efe(contenido)
      end
    end

    def cuentas_bancarias_no_incluidas(cuentas_ids)
      bancos = CuentaBancaria.includes(:divisa, :cuenta_contable, :cuenta_contable_prima).order(:id)
      enlaces = bancos.flat_map do |banco|
        [
          { banco: banco, cuenta: banco.cuenta_contable, rol: 'principal' },
          { banco: banco, cuenta: banco.cuenta_contable_prima, rol: 'extranjera' }
        ].select { |enlace| enlace[:cuenta].present? }
      end
      enlaces.reject { |enlace| cuentas_ids.include?(enlace[:cuenta].id) }
        .group_by { |enlace| enlace[:cuenta].id }
        .map do |_cuenta_id, enlaces_cuenta|
          cuenta = enlaces_cuenta.first[:cuenta]
          { cuenta_contable: serializar_cuenta_diagnostico(cuenta),
            cuentas_bancarias: enlaces_cuenta.map do |enlace|
              { cuenta_bancaria_id: enlace[:banco].id, descripcion: enlace[:banco].descripcion,
                divisa: enlace[:banco].divisa&.nombre, rol: enlace[:rol] }
            end }
        end
    end

    def serializar_cuenta_diagnostico(cuenta)
      { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, activa: cuenta.estado }
    end

    def normalizar_filtros_balance!(params)
      params = params.to_h.with_indifferent_access
      extras = params.keys.map(&:to_s) - %w[fecha_corte periodo_fiscal_id page per_page]
      raise ErrorConsulta, "Parámetros desconocidos: #{extras.join(', ')}." if extras.any?

      periodo = nil
      if params[:periodo_fiscal_id].present?
        periodo_id = entero_positivo!(params[:periodo_fiscal_id], 'periodo_fiscal_id')
        periodo = PeriodoFiscal.find_by(id: periodo_id)
        raise ErrorConsulta, 'No existe el período fiscal indicado.' unless periodo
      end
      fecha_corte = parsear_fecha!(params[:fecha_corte], 'fecha_corte') if params[:fecha_corte].present?
      fecha_corte ||= periodo&.fecha_cierre&.to_date
      raise ErrorConsulta, 'Debe indicar fecha_corte o un período fiscal.' unless fecha_corte
      if periodo && (fecha_corte < periodo.fecha_inicio.to_date || fecha_corte > periodo.fecha_cierre.to_date)
        raise ErrorConsulta, 'La fecha de corte debe estar dentro del período fiscal seleccionado.'
      end

      page = entero_positivo!(params[:page].presence || 1, 'page')
      per_page = entero_positivo!(params[:per_page].presence || DEFAULT_PER_PAGE, 'per_page')
      raise ErrorConsulta, "per_page no puede superar #{MAX_PER_PAGE}." if per_page > MAX_PER_PAGE
      { periodo_fiscal: periodo, fecha_corte: fecha_corte, page: page, per_page: per_page, offset: (page - 1) * per_page }
    end

    def validar_fechas_balance!
      sin_fecha = DetalleAsientoContable.joins(:cabeza_asiento_contable, :cuenta_contable_auxiliar)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: nil })
        .where(cuentas_contables: { tipo: %w[R N], is_control: false })
      if sin_fecha.exists?
        raise ErrorConsulta, 'Hay asientos reales o nominales validados sin fecha equivalente. Asígneles una fecha antes de generar el Balance General.'
      end
    end

    def resolver_categoria_balance(cuenta, fecha, cuentas, clasificaciones)
      actual = cuenta
      visitados = Set.new
      while actual
        raise ErrorConsulta, 'La jerarquía de cuentas contiene un ciclo.' unless visitados.add?(actual.id)

        vigentes = (clasificaciones[actual.id] || []).select { |registro| registro.vigente_desde <= fecha }
        registro = vigentes.max_by { |item| [item.vigente_desde, item.id] }
        if registro
          categoria = registro.balance_categoria
          return categoria if categoria.present? && categoria != 'heredar'
        end
        actual = cuentas[actual.cuenta_control_id]
      end
      nil
    end

    def validar_categoria_balance_origen!(cuenta, categoria)
      unless %w[activo contraactivo pasivo patrimonio].include?(categoria)
        raise ErrorConsulta, "La cuenta real #{cuenta.codigo} tiene una clasificación de Balance no reconocida. Corrija la clasificación financiera."
      end
      origen_esperado = categoria == 'activo' ? 'D' : 'C'
      return if cuenta.origen == origen_esperado

      raise ErrorConsulta, "La cuenta real #{cuenta.codigo} tiene origen #{cuenta.origen}, incompatible con la clasificación #{categoria}. Corrija la clasificación financiera."
    end

    def validar_cuenta_nominal!(filtros)
      return unless filtros[:cuenta_contable_id]

      cuenta = CuentaContable.find(filtros[:cuenta_contable_id])
      raise ErrorConsulta, 'El Estado de Resultados solo admite cuentas nominales (tipo N).' unless cuenta.tipo == 'N'
    end

    def movimientos_nominales_por_fecha(relation)
      debito = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credito = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      relation.group('cuentas_contables.id', 'DATE(cabezas_asientos_contables.fecha_equivalente)')
        .pluck(
          Arel.sql('cuentas_contables.id'),
          Arel.sql('DATE(cabezas_asientos_contables.fecha_equivalente)'),
          Arel.sql("SUM(#{debito})"),
          Arel.sql("SUM(#{credito})")
        ).map do |cuenta_id, fecha, debitos, creditos|
          { 'cuenta_id' => cuenta_id, 'fecha' => fecha, 'debitos' => debitos, 'creditos' => creditos }
        end
    end

    def movimientos_nominales_sin_fecha(filtros)
      relation = DetalleAsientoContable.joins(:cabeza_asiento_contable, :cuenta_contable_auxiliar)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: nil })
        .where(cuentas_contables: { is_control: false, tipo: 'N' })
        .where("cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'cierre_nominal'")
        .where("cabezas_asientos_contables.operacion_cierre_anual IS DISTINCT FROM 'reverso_nominal'")
      relation = relation.where(cuentas_contables: { id: filtros[:cuenta_ids] }) if filtros[:cuenta_ids]
      if filtros[:entidad_type]
        relation = relation.where(entidad_type: filtros[:entidad_type], entidad_id: filtros[:entidad_id])
      end
      relation
    end

    def ids_ancestros(cuenta_id, cuentas)
      ids = []
      actual = cuentas[cuenta_id]
      visitados = Set.new
      while actual&.cuenta_control_id
        raise ErrorConsulta, 'La jerarquía de cuentas contiene un ciclo.' unless visitados.add?(actual.id)

        ids << actual.cuenta_control_id
        actual = cuentas[actual.cuenta_control_id]
      end
      ids
    end

    def resolver_categoria_historica(cuenta, fecha, cuentas, clasificaciones)
      actual = cuenta
      visitados = Set.new
      while actual
        raise ErrorConsulta, 'La jerarquía de cuentas contiene un ciclo.' unless visitados.add?(actual.id)

        vigentes = (clasificaciones[actual.id] || []).select { |registro| registro.vigente_desde <= fecha }
        registro = vigentes.max_by { |item| [item.vigente_desde, item.id] }
        if registro
          categoria = registro.estado_resultados_categoria
          return categoria if categoria.present? && categoria != 'heredar'
        end
        actual = cuentas[actual.cuenta_control_id]
      end
      nil
    end

    def validar_categoria_origen!(cuenta, categoria)
      origen_esperado = case categoria
      when 'ingreso', 'otros_ingresos', 'contracosto' then 'C'
      when 'contraingreso', 'costo', 'gasto', 'gasto_financiero', 'otros_gastos' then 'D'
      end
      return if cuenta.origen == origen_esperado

      raise ErrorConsulta, "La cuenta nominal #{cuenta.codigo} tiene origen #{cuenta.origen}, incompatible con la clasificación #{categoria}. Corrija la clasificación financiera."
    end

    def importe_estado_resultados(categoria, debitos, creditos)
      %w[ingreso otros_ingresos contracosto].include?(categoria) ? creditos - debitos : debitos - creditos
    end

    def serializar_cuenta_contable(cuenta, cuentas)
      control = cuentas[cuenta.cuenta_control_id]
      {
        id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion,
        cuenta_control: control && { id: control.id, codigo: control.codigo, descripcion: control.descripcion }
      }
    end

    def normalizar_filtros!(params)
      params = params.to_h.with_indifferent_access
      extras = params.keys.map(&:to_s) - QUERY_KEYS
      raise ErrorConsulta, "Parámetros desconocidos: #{extras.join(', ')}." if extras.any?

      periodo = nil
      if params[:periodo_fiscal_id].present?
        periodo_id = entero_positivo!(params[:periodo_fiscal_id], 'periodo_fiscal_id')
        periodo = PeriodoFiscal.find_by(id: periodo_id)
        raise ErrorConsulta, 'No existe el período fiscal indicado.' unless periodo
      end

      desde = parsear_fecha!(params[:desde], 'desde') if params[:desde].present?
      hasta = parsear_fecha!(params[:hasta], 'hasta') if params[:hasta].present?
      if periodo
        desde ||= periodo.fecha_inicio.to_date
        hasta ||= periodo.fecha_cierre.to_date
        unless desde >= periodo.fecha_inicio.to_date && hasta <= periodo.fecha_cierre.to_date
          raise ErrorConsulta, 'El rango de fechas debe estar dentro del período fiscal seleccionado.'
        end
      end
      raise ErrorConsulta, 'Debe indicar un período fiscal o las fechas desde y hasta.' unless desde && hasta
      raise ErrorConsulta, 'La fecha desde no puede ser posterior a hasta.' if desde > hasta

      cuenta_ids = nil
      if params[:cuenta_contable_id].present?
        cuenta_id = entero_positivo!(params[:cuenta_contable_id], 'cuenta_contable_id')
        cuenta = CuentaContable.find_by(id: cuenta_id)
        raise ErrorConsulta, 'No existe la cuenta contable indicada.' unless cuenta
        cuenta_ids = cuenta.is_control ? auxiliares_descendientes_ids(cuenta.id) : [cuenta.id]
      end

      entidad_type = params[:entidad_type].presence&.to_s
      entidad_id = params[:entidad_id].presence && entero_positivo!(params[:entidad_id], 'entidad_id')
      if entidad_type.present? != entidad_id.present?
        raise ErrorConsulta, 'Debe indicar entidad_type y entidad_id juntos.'
      end
      if entidad_type && !entidad_type.match?(/\A[A-Z][A-Za-z0-9_:]{0,99}\z/)
        raise ErrorConsulta, 'El tipo de entidad indicado no es válido.'
      end

      page = entero_positivo!(params[:page].presence || 1, 'page')
      per_page = entero_positivo!(params[:per_page].presence || DEFAULT_PER_PAGE, 'per_page')
      raise ErrorConsulta, "per_page no puede superar #{MAX_PER_PAGE}." if per_page > MAX_PER_PAGE

      {
        periodo_fiscal: periodo, desde: desde, hasta: hasta, cuenta_ids: cuenta_ids,
        cuenta_contable_id: params[:cuenta_contable_id].present? ? entero_positivo!(params[:cuenta_contable_id], 'cuenta_contable_id') : nil,
        entidad_type: entidad_type, entidad_id: entidad_id, page: page, per_page: per_page,
        offset: (page - 1) * per_page
      }
    end

    def movimientos_base(filtros)
      relation = DetalleAsientoContable.joins(:cabeza_asiento_contable, :cuenta_contable_auxiliar)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true })
        .where(cuentas_contables: { is_control: false })
        .where('cabezas_asientos_contables.fecha_equivalente <= ?', filtros[:hasta].end_of_day)
      relation = relation.where(cuentas_contables: { id: filtros[:cuenta_ids] }) if filtros[:cuenta_ids]
      if filtros[:entidad_type]
        relation = relation.where(entidad_type: filtros[:entidad_type], entidad_id: filtros[:entidad_id])
      end
      relation
    end

    def auxiliares_descendientes_ids(cuenta_control_id)
      sql = CuentaContable.sanitize_sql_array([<<~SQL.squish, cuenta_control_id])
        WITH RECURSIVE cuentas_descendientes(id) AS (
          SELECT id FROM cuentas_contables WHERE cuenta_control_id = ?
          UNION
          SELECT cuenta_hija.id
          FROM cuentas_contables AS cuenta_hija
          INNER JOIN cuentas_descendientes AS descendiente
            ON cuenta_hija.cuenta_control_id = descendiente.id
        )
        SELECT id FROM cuentas_descendientes
        WHERE id IN (SELECT id FROM cuentas_contables WHERE is_control = FALSE)
      SQL
      CuentaContable.connection.select_values(sql)
    end

    def filas_libro_mayor(relation, filtros)
      debito = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credito = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      selecion = [
        'detalles_asientos_contables.id AS detalle_id',
        'detalles_asientos_contables.cuenta_contable_auxiliar_id AS cuenta_id',
        'detalles_asientos_contables.cuenta_contable_control_id AS cuenta_control_id',
        'detalles_asientos_contables.entidad_type AS entidad_type',
        'detalles_asientos_contables.entidad_id AS entidad_id',
        'cabezas_asientos_contables.id AS asiento_id',
        'cabezas_asientos_contables.codigo AS asiento_codigo',
        'cabezas_asientos_contables.tipo AS asiento_tipo',
        'cabezas_asientos_contables.fecha_equivalente AS fecha',
        'cabezas_asientos_contables.comentario AS comentario',
        'cuentas_contables.codigo AS cuenta_codigo',
        'cuentas_contables.descripcion AS cuenta_descripcion',
        'cuentas_contables.estado AS cuenta_activa',
        "#{debito} AS debito",
        "#{credito} AS credito",
        "SUM(#{debito} - #{credito}) OVER (PARTITION BY detalles_asientos_contables.cuenta_contable_auxiliar_id ORDER BY cabezas_asientos_contables.fecha_equivalente, cabezas_asientos_contables.id, detalles_asientos_contables.id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS saldo_acumulado"
      ]
      relation = relation.joins('LEFT JOIN cuentas_contables AS cuenta_control ON cuenta_control.id = cuentas_contables.cuenta_control_id')
      selecion.concat([
        'cuenta_control.codigo AS cuenta_control_codigo',
        'cuenta_control.descripcion AS cuenta_control_descripcion',
        'cuenta_control.estado AS cuenta_control_activa'
      ])
      sql_subconsulta = relation.select(selecion.join(', ')).to_sql
      sql = DetalleAsientoContable.sanitize_sql_array([
        "SELECT * FROM (#{sql_subconsulta}) AS libro WHERE fecha >= ? ORDER BY fecha, asiento_id, detalle_id LIMIT ? OFFSET ?",
        filtros[:desde].beginning_of_day, filtros[:per_page], filtros[:offset]
      ])
      DetalleAsientoContable.find_by_sql(sql)
    end

    def agregados_por_cuenta(relation)
      debito = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credito = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      relation.joins('LEFT JOIN cuentas_contables AS cuenta_control ON cuenta_control.id = cuentas_contables.cuenta_control_id')
        .group('cuentas_contables.id', 'cuenta_control.id')
        .select(
          'cuentas_contables.id AS cuenta_contable_auxiliar_id', 'cuentas_contables.codigo AS cuenta_codigo',
          'cuentas_contables.descripcion AS cuenta_descripcion', 'cuentas_contables.estado AS cuenta_activa',
          'cuenta_control.id AS cuenta_control_id', 'cuenta_control.codigo AS cuenta_control_codigo',
          'cuenta_control.descripcion AS cuenta_control_descripcion', 'cuenta_control.estado AS cuenta_control_activa',
          "SUM(#{debito}) AS debitos", "SUM(#{credito}) AS creditos"
        ).order('cuentas_contables.codigo ASC')
    end

    def sumar(relation)
      debito = 'COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric'
      credito = 'COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric'
      values = relation.pick(
        Arel.sql("COALESCE(SUM(#{debito}), 0)"), Arel.sql("COALESCE(SUM(#{credito}), 0)")
      )
      { debito: values&.first.to_d || 0.to_d, credito: values&.second.to_d || 0.to_d }
    end

    def totales_saldos_por_cuenta(relation)
      agrupados = agregados_por_cuenta(relation).except(:order).to_sql
      values = CuentaContable.connection.select_one(<<~SQL.squish)
        SELECT COALESCE(SUM(GREATEST(debitos - creditos, 0)), 0) AS deudor,
          COALESCE(SUM(GREATEST(creditos - debitos, 0)), 0) AS acreedor
        FROM (#{agrupados}) AS saldos_por_cuenta
      SQL
      { deudor: values.fetch('deudor').to_d, acreedor: values.fetch('acreedor').to_d }
    end

    def metadatos_pendientes_fallidos(filtros)
      query = ContabilizacionAutomatica.where(fecha: filtros[:desde]..filtros[:hasta], estado: %w[pendiente procesando fallida])
      conteos = query.group(:estado).count
      {
        excluidos_de_totales: true,
        nota: 'Estos asientos aún no tienen un posting validado; el conteo se filtra por fecha y no por cuenta o entidad.',
        pendientes: conteos.fetch('pendiente', 0),
        procesando: conteos.fetch('procesando', 0),
        fallidos: conteos.fetch('fallida', 0)
      }
    end

    def serializar_fila_libro(fila)
      {
        id: fila.read_attribute('detalle_id'),
        fecha: fila.read_attribute('fecha'),
        asiento: {
          id: fila.read_attribute('asiento_id'), codigo: fila.read_attribute('asiento_codigo'),
          tipo: fila.read_attribute('asiento_tipo'), comentario: fila.read_attribute('comentario')
        },
        cuenta: {
          id: fila.read_attribute('cuenta_id'), codigo: fila.read_attribute('cuenta_codigo'),
          descripcion: fila.read_attribute('cuenta_descripcion'), activa: fila.read_attribute('cuenta_activa'),
          cuenta_control: {
            id: fila.read_attribute('cuenta_control_id'), codigo: fila.read_attribute('cuenta_control_codigo'),
            descripcion: fila.read_attribute('cuenta_control_descripcion'), activa: fila.read_attribute('cuenta_control_activa')
          }
        },
        entidad_type: fila.read_attribute('entidad_type'), entidad_id: fila.read_attribute('entidad_id'),
        debito: decimal(fila.read_attribute('debito').to_d), credito: decimal(fila.read_attribute('credito').to_d),
        saldo_acumulado: decimal(fila.read_attribute('saldo_acumulado').to_d)
      }
    end

    def serializar_cuenta(fila)
      {
        id: fila.cuenta_contable_auxiliar_id,
        codigo: fila.cuenta_codigo,
        descripcion: fila.cuenta_descripcion,
        activa: fila.cuenta_activa,
        cuenta_control: {
          id: fila.cuenta_control_id, codigo: fila.cuenta_control_codigo,
          descripcion: fila.cuenta_control_descripcion, activa: fila.cuenta_control_activa
        }
      }
    end

    def serializar_filtros(filtros)
      {
        periodo_fiscal_id: filtros[:periodo_fiscal]&.id,
        desde: filtros[:desde], hasta: filtros[:hasta],
        cuenta_contable_id: filtros[:cuenta_contable_id],
        entidad_type: filtros[:entidad_type], entidad_id: filtros[:entidad_id]
      }
    end

    def metadata_paginacion(total, filtros)
      { page: filtros[:page], per_page: filtros[:per_page], total_registros: total, total_paginas: (total.to_f / filtros[:per_page]).ceil }
    end

    def parsear_fecha!(value, nombre)
      Date.iso8601(value.to_s)
    rescue ArgumentError, TypeError
      raise ErrorConsulta, "La fecha #{nombre} debe tener formato YYYY-MM-DD."
    end

    def entero_positivo!(value, nombre)
      entero = Integer(value.to_s, 10)
      raise ErrorConsulta, "#{nombre} debe ser mayor que cero." unless entero.positive?
      entero
    rescue ArgumentError, TypeError
      raise ErrorConsulta, "#{nombre} debe ser un entero válido."
    end

    def decimal(value)
      value.to_d.round(6, BigDecimal::ROUND_HALF_UP).to_s('F')
    end
  end
end
