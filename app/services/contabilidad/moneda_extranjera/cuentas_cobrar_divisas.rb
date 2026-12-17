module Contabilidad
  module MonedaExtranjera
    class CuentasCobrarDivisas
      class Error < StandardError; end

      BUCKETS = %w[sin_vencimiento por_vencer 0_30 31_60 61_90 91_mas].freeze
      MAX_PER_PAGE = 250

      def reporte(as_of:, cliente_id: nil, divisa_id: nil, page: 1, per_page: 20)
        fecha = fecha_as_of!(as_of)
        facturas, bloqueos = facturas_fx_verificables(fecha, cliente_id: cliente_id, divisa_id: divisa_id)
        abiertas = facturas.filter_map do |factura, saldos|
          next unless saldos[:divisa].positive? && saldos[:funcional].positive?

          fila_factura(factura, saldos, fecha)
        end
        filas = agrupar(abiertas)
        pagina, por_pagina = paginacion!(page, per_page)
        total = filas.length
        paginadas = filas.sort_by { |fila| [fila[:cliente_nombre].to_s.downcase, fila[:codigo].to_s, fila[:cliente_id]] }
          .slice((pagina - 1) * por_pagina, por_pagina) || []
        facturas_ordenadas = abiertas.sort_by { |fila| [fila[:cliente_nombre].to_s.downcase, fila[:fecha_equivalente], fila[:id]] }
        facturas_paginadas = facturas_ordenadas.slice((pagina - 1) * por_pagina, por_pagina) || []

        {
          estado: 'disponible',
          as_of: fecha.iso8601,
          moneda_funcional: moneda_funcional,
          saldos: paginadas,
          facturas: {
            data: facturas_paginadas,
            page: pagina,
            per_page: por_pagina,
            total_registros: abiertas.length,
            total_paginas: [(abiertas.length.to_f / por_pagina).ceil, 1].max
          },
          pagination: { page: pagina, per_page: por_pagina, total_registros: total, total_paginas: [(total.to_f / por_pagina).ceil, 1].max },
          bloqueos_fx: bloqueos
        }
      end

      def detalle_cliente(cliente_id:, as_of:, divisa_id: nil, page: 1, per_page: 20)
        resultado = reporte(as_of: as_of, cliente_id: cliente_id, divisa_id: divisa_id, page: page, per_page: per_page)
        saldos = resultado[:saldos]
        resultado.except(:saldos, :facturas, :pagination).merge(
          saldos_por_divisa: saldos,
          facturas_fx: resultado[:facturas]
        )
      end

      def dashboard_antiguedad(as_of:)
        fecha = fecha_as_of!(as_of)
        filas, = facturas_fx_verificables(fecha)
        resultado = Hash.new { |hash, key| hash[key] = { original: 0.to_d, funcional: 0.to_d, count: 0 } }
        filas.each do |factura, saldo|
          next unless saldo[:divisa].positive? && saldo[:funcional].positive?

          bucket = bucket_para(factura.fecha_vencimiento, fecha)
          agregado = resultado[[factura.divisa_id, codigo_divisa_snapshot(factura), bucket]]
          agregado[:original] += saldo[:divisa]
          agregado[:funcional] += saldo[:funcional]
          agregado[:count] += 1
        end
        serializar_dashboard_rows(resultado)
      end

      def dashboard_saldos_mensuales(desde:, hasta:)
        inicio = fecha_as_of!(desde).beginning_of_month
        fin = fecha_as_of!(hasta)
        raise Error, 'El rango del dashboard no es válido.' if inicio > fin

        filas = []
        cursor = inicio
        while cursor <= fin
          as_of = [cursor.end_of_month, fin].min
          facturas, = facturas_fx_verificables(as_of)
          agregados = Hash.new { |hash, key| hash[key] = { original: 0.to_d, funcional: 0.to_d, count: 0 } }
          facturas.each do |factura, saldo|
            next unless saldo[:divisa].positive? && saldo[:funcional].positive?

            agregado = agregados[[factura.divisa_id, codigo_divisa_snapshot(factura)]]
            agregado[:original] += saldo[:divisa]
            agregado[:funcional] += saldo[:funcional]
            agregado[:count] += 1
          end
          agregados.each do |(divisa_id, codigo), agregado|
            filas << {
              pending_month: cursor.strftime('%Y-%m'),
              currency_id: divisa_id,
              currency_code: codigo,
              pending_amount: decimal(agregado[:original]),
              pending_functional_amount: decimal(agregado[:funcional]),
              invoice_count: agregado[:count]
            }
          end
          cursor = cursor.next_month.beginning_of_month
        end
        filas
      end

      private

      def facturas_fx_verificables(fecha, cliente_id: nil, divisa_id: nil)
        scope = CabeceraFactura.includes(:cliente, :divisa)
          .where(tipo: 'venta', condicion: 'Crédito', estado: true, is_nota: false)
          .where('fecha_equivalente <= ?', fecha.end_of_day)
          .left_outer_joins(:divisa)
          .where(<<~SQL.squish)
            (divisas.id IS NOT NULL AND divisas.is_principal = FALSE)
            OR (
              cabecera_facturas.divisa_id IS NULL AND (
                cabecera_facturas.configuracion_moneda_extranjera_id IS NOT NULL OR
                cabecera_facturas.fuente_tasa_fx IS NOT NULL OR
                cabecera_facturas.divisa_funcional_id IS NOT NULL OR
                cabecera_facturas.divisa_codigo_snapshot IS NOT NULL OR
                (cabecera_facturas.tasa_aplicada IS NOT NULL AND cabecera_facturas.tasa_aplicada <> 1)
              )
            )
            OR (
              divisas.is_principal = TRUE AND (
                cabecera_facturas.configuracion_moneda_extranjera_id IS NOT NULL OR
                cabecera_facturas.fuente_tasa_fx IS NOT NULL OR
                (cabecera_facturas.divisa_codigo_snapshot IS NOT NULL AND
                  cabecera_facturas.divisa_funcional_codigo_snapshot IS NOT NULL AND
                  UPPER(cabecera_facturas.divisa_codigo_snapshot) <> UPPER(cabecera_facturas.divisa_funcional_codigo_snapshot)) OR
                (cabecera_facturas.tasa_aplicada IS NOT NULL AND cabecera_facturas.tasa_aplicada <> 1)
              )
            )
          SQL
        scope = scope.where(cliente_id: cliente_id) if cliente_id.present?
        scope = scope.where(divisa_id: divisa_id) if divisa_id.present?
        facturas = scope.to_a
        ids = facturas.map(&:id)
        partidas = PartidaCuentaCobrarDivisa.includes(:detalle_asiento_contable)
          .where(cabecera_factura_id: ids, fecha_operacion: ..fecha)
          .order(:fecha_operacion, :id).group_by(&:cabecera_factura_id)
        bloqueos = []
        filas = facturas.filter_map do |factura|
          eventos = partidas[factura.id].to_a
          unless snapshot_completo?(factura) && evento_inicial_valido?(factura, eventos)
            bloqueos << {
              codigo: 'snapshot_fx_incompleto',
              mensaje: 'Factura extranjera excluida por falta de snapshot CxC y evidencia GL completa; no se realizó backfill.',
              documentos: [identidad_documento_fx(factura)]
            }
            next
          end
          saldo = saldo_partidas(eventos)
          if saldo[:divisa].negative? || saldo[:funcional].negative? || saldo[:divisa].zero? != saldo[:funcional].zero?
            bloqueos << {
              codigo: 'saldo_fx_inconsistente',
              mensaje: 'Factura extranjera excluida porque el saldo original y su equivalente funcional no permiten confirmar el mismo estado de liquidación.',
              documentos: [identidad_documento_fx(factura)]
            }
            next
          end
          [factura, saldo]
        end
        [filas, combinar_bloqueos(bloqueos)]
      end

      def snapshot_completo?(factura)
        if factura.es_apertura_auxiliar?
          doc = AperturaAuxiliarDocumento.find_by(cabecera_factura_id: factura.id, tipo: 'cxc')
          return !!(doc&.aprobado? && doc.entidad_id == factura.cliente_id && doc.divisa_id == factura.divisa_id &&
            doc.importe_divisa == factura.total_divisa_decimal && doc.importe_funcional == factura.total_funcional_decimal)
        end
        snapshot = factura.cliente_id.present? && factura.divisa.present? &&
          ImportesFacturaVenta.new.venta_fx_snapshot_completo?(factura) &&
          factura.total_divisa_decimal.present? && factura.total_funcional_decimal.present?
        snapshot && TasaFacturaVenta.new.validar_snapshot!(factura: factura)
      rescue TasaFacturaVenta::Error
        false
      end

      def evento_inicial_valido?(factura, eventos)
        if factura.es_apertura_auxiliar?
          iniciales = eventos.select { |p| p.evento == 'apertura' && p.lado == 'debito' }
          return iniciales.one? && iniciales.first.origen_inicial_coincide? &&
            iniciales.first.origen_type == 'AperturaAuxiliarDocumento' &&
            iniciales.first.origen_id == iniciales.first.apertura_auxiliar_documento_id
        end
        iniciales = eventos.select { |partida| partida.evento == 'factura' && partida.lado == 'debito' }
        return false unless iniciales.one?

        inicial = iniciales.first
        detalle = inicial.detalle_asiento_contable
        contabilizacion = detalle&.cabeza_asiento_contable&.contabilizacion_automatica
        inicial.snapshot_factura_coincide? && inicial.revision == 1 &&
          inicial.idempotency_key == "factura_cxc_fx:#{factura.id}:factura:1" &&
          inicial.origen_type == 'CabeceraFactura' && inicial.origen_id == factura.id &&
          inicial.origen_detalle_type.blank? && inicial.origen_detalle_id.blank? && inicial.partida_origen_id.nil? &&
          detalle.present? && contabilizacion&.procesada? && contabilizacion.evento_key == 'factura_venta_credito' &&
          contabilizacion.origen_type == 'CabeceraFactura' && contabilizacion.origen_id == factura.id &&
          detalle.rol_contable.to_s == 'cuenta_por_cobrar' &&
          detalle.tercero_type == 'Cliente' && detalle.tercero_id == factura.cliente_id &&
          detalle.origen_type == 'CabeceraFactura' && detalle.origen_id == factura.id &&
          detalle.cuenta_contable_auxiliar_id.present? &&
          BigDecimal(detalle.valor_debito.to_s).round(6, BigDecimal::ROUND_HALF_UP) ==
            BigDecimal(factura.total_funcional_decimal.to_s).round(6, BigDecimal::ROUND_HALF_UP) &&
          BigDecimal((detalle.valor_credito || 0).to_s).round(6, BigDecimal::ROUND_HALF_UP).zero?
      rescue ArgumentError, TypeError, FloatDomainError
        false
      end

      def saldo_partidas(eventos)
        eventos.each_with_object({ divisa: 0.to_d, funcional: 0.to_d }) do |partida, saldo|
          signo = partida.lado == 'debito' ? 1.to_d : -1.to_d
          saldo[:divisa] += signo * BigDecimal(partida.importe_divisa.to_s)
          saldo[:funcional] += signo * BigDecimal(partida.importe_funcional.to_s)
        end
      end

      def fila_factura(factura, saldos, fecha)
        divisa = factura.divisa
        bucket = bucket_para(factura.fecha_vencimiento, fecha)
        inicial = PartidaCuentaCobrarDivisa.find_by(cabecera_factura_id: factura.id, evento: %w[factura apertura], fecha_operacion: ..fecha)
        detalle = inicial&.detalle_asiento_contable || inicial&.apertura_auxiliar_documento&.apertura_contable_linea&.detalle_asiento_contable
        {
          id: factura.id,
          cliente_id: factura.cliente_id,
          cliente_nombre: factura.cliente&.nombre_completo,
          numero_documento: factura.numero_comprobante.presence || factura.numero_factura.to_s,
          divisa_id: factura.divisa_id,
          codigo_snapshot: factura.divisa_codigo_snapshot,
          total_divisa: factura.total_divisa_decimal.to_s('F'),
          saldo_divisa: saldos[:divisa].round(6, BigDecimal::ROUND_HALF_UP).to_s('F'),
          saldo_funcional: saldos[:funcional].round(6, BigDecimal::ROUND_HALF_UP).to_s('F'),
          fecha_equivalente: factura.fecha_equivalente&.to_date&.iso8601,
          fecha_vencimiento: factura.fecha_vencimiento&.to_date&.iso8601,
          bucket_antiguedad: bucket,
          cuenta_contable_control_id: detalle&.cuenta_contable_control_id,
          cuenta_contable_auxiliar_id: detalle&.cuenta_contable_auxiliar_id,
          codigo: codigo_divisa_snapshot(factura),
          codigo_actual: codigo_divisa(divisa)
        }
      end

      def agrupar(facturas)
        facturas.group_by { |factura| [factura[:cliente_id], factura[:divisa_id]] }.map do |(cliente_id, divisa_id), filas|
          primer = filas.first
          antiguedad = BUCKETS.index_with { '0.000000' }
          antiguedad_funcional = BUCKETS.index_with { '0.000000' }
          acumulados = BUCKETS.index_with { 0.to_d }
          acumulados_funcionales = BUCKETS.index_with { 0.to_d }
          filas.each do |fila|
            key = fila[:bucket_antiguedad]
            acumulados[key] += BigDecimal(fila[:saldo_divisa])
            acumulados_funcionales[key] += BigDecimal(fila[:saldo_funcional])
          end
          acumulados.each { |key, value| antiguedad[key] = value.round(6, BigDecimal::ROUND_HALF_UP).to_s('F') }
          acumulados_funcionales.each { |key, value| antiguedad_funcional[key] = value.round(6, BigDecimal::ROUND_HALF_UP).to_s('F') }
          {
            cliente_id: cliente_id,
            cliente_nombre: primer[:cliente_nombre],
            divisa_id: divisa_id,
            codigo: primer[:codigo],
            codigo_actual: primer[:codigo_actual],
            nombre: Divisa.find_by(id: divisa_id)&.nombre,
            saldo_divisa: acumulados.values.sum.round(6, BigDecimal::ROUND_HALF_UP).to_s('F'),
            saldo_funcional: acumulados_funcionales.values.sum.round(6, BigDecimal::ROUND_HALF_UP).to_s('F'),
            cantidad_facturas: filas.length,
            antiguedad: antiguedad,
            antiguedad_funcional: antiguedad_funcional
          }
        end
      end

      def bucket_para(fecha_vencimiento, as_of)
        return 'sin_vencimiento' unless fecha_vencimiento
        return 'por_vencer' if fecha_vencimiento.to_date > as_of

        dias = (as_of - fecha_vencimiento.to_date).to_i
        return '0_30' if dias <= 30
        return '31_60' if dias <= 60
        return '61_90' if dias <= 90

        '91_mas'
      end

      def combinar_bloqueos(bloqueos)
        documentos = bloqueos.flat_map { |bloqueo| bloqueo[:documentos] }.uniq { |documento| documento[:id] }
        documentos.empty? ? [] : [{
          codigo: 'evidencia_cxc_fx_incompleta',
          mensaje: 'Hay facturas extranjeras excluidas por falta de snapshot CxC y vínculo GL verificable; no se realizó backfill.',
          documentos: documentos
        }]
      end

      def identidad_documento_fx(factura)
        {
          id: factura.id,
          numero_documento: factura.numero_comprobante.presence || factura.numero_factura.to_s,
          fecha_equivalente: factura.fecha_equivalente&.to_date&.iso8601,
          divisa_id: factura.divisa_id,
          divisa_codigo: factura.divisa_codigo_snapshot.presence || 'Divisa desconocida',
          divisa_nombre: factura.divisa&.nombre || 'Divisa desconocida'
        }
      end

      def serializar_dashboard_rows(resultado)
        resultado.map do |(divisa_id, codigo, bucket), valores|
          {
            aging_bucket: bucket,
            currency_id: divisa_id,
            currency_code: codigo,
            pending_amount: decimal(valores[:original]),
            pending_functional_amount: decimal(valores[:funcional]),
            invoice_count: valores[:count]
          }
        end
      end

      def decimal(value)
        value.round(6, BigDecimal::ROUND_HALF_UP).to_s('F')
      end

      def codigo_divisa(divisa)
        divisa&.code.presence || divisa&.simbolo.presence || divisa&.nombre
      end

      def codigo_divisa_snapshot(factura)
        factura.divisa_codigo_snapshot.presence || codigo_divisa(factura.divisa)
      end

      def moneda_funcional
        divisa = Divisa.find_by(estado: true, is_principal: true)
        { id: divisa&.id, codigo: divisa&.code.presence || divisa&.simbolo, nombre: divisa&.nombre }
      end

      def fecha_as_of!(value)
        Date.iso8601(value.to_s)
      rescue ArgumentError, TypeError
        raise Error, 'El parámetro as_of debe ser una fecha ISO válida.'
      end

      def paginacion!(page, per_page)
        pagina = Integer(page)
        por_pagina = Integer(per_page)
        raise Error, 'La paginación debe usar valores positivos.' unless pagina.positive? && por_pagina.positive?

        [pagina, [por_pagina, MAX_PER_PAGE].min]
      rescue ArgumentError, TypeError
        raise Error, 'La paginación debe usar valores enteros válidos.'
      end
    end
  end
end
