require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class Generador
      def initialize(cuenta_resolver: CuentaResolver.new)
        @cuenta_resolver = cuenta_resolver
        @importe_resolver = ImporteResolver.new
      end

      def proponer_vigente(key:, fecha:, **args)
        plantillas = PlantillaAsientoAutomatico.vigente(key, fecha).to_a
        raise ReglaIncompletaError, ['No hay una plantilla activa vigente para el evento.'] if plantillas.empty?
        if plantillas.length > 1
          raise ReglaIncompletaError, ['Hay más de una versión activa de la plantilla para la fecha del evento.']
        end

        proponer(plantilla: plantillas.first, fecha: fecha, **args)
      end

      # Devuelve una propuesta ordenada; no crea ni publica el asiento.
      # `contexto` admite :entidad y metadatos de tercero/documento para trazabilidad futura.
      def proponer(plantilla:, fecha:, evento_key:, origen_type:, origen_id:, revision:, importes:, contexto: {}, importes_por_detalle: {}, conversion_factor: BigDecimal('1'), previsualizacion: false, detalles_omitidos_ids: [])
        fecha = fecha.to_date
        conversion_factor = validar_factor_conversion!(conversion_factor)
        unless (previsualizacion || plantilla&.estado) && fecha >= plantilla.vigente_desde && (!plantilla.vigente_hasta || fecha <= plantilla.vigente_hasta)
          raise ReglaIncompletaError, ['No existe una plantilla activa vigente para la fecha del evento.']
        end
        plantilla.validar_completa!
        validar_identidad_evento!(evento_key, origen_type, origen_id, revision)

        lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a.sort_by(&:orden)
        lineas.each do |linea|
          unless LineaPlantillaAsientoAutomatico::AMBITOS_VALIDOS.include?(ambito(linea))
            raise ReglaIncompletaError, ["La línea #{value(linea, :orden)} tiene un ámbito desconocido."]
          end
        end
        requiere_detalles = lineas.any? { |linea| ambito(linea) == 'detalle' }
        requiere_pagos = lineas.any? { |linea| ambito(linea) == 'pago' }
        requiere_aplicaciones = lineas.any? { |linea| ambito(linea) == 'aplicacion' }
        es_factura = origen_type.to_s == 'CabeceraFactura'
        es_detalle_conduce_cogs = %w[factura_venta_costo_ventas conduce_independiente_costo_diferido].include?(evento_key.to_s) && origen_type.to_s == 'DetalleConduce'
        if requiere_pagos && !%w[factura_venta_contado factura_compra_contado recibo_ingreso pago_suplidor_cheque pago_suplidor_fx].include?(evento_key.to_s)
          raise ReglaIncompletaError, ['Las líneas por forma de pago solo están habilitadas para ventas de contado y recibos de ingreso.']
        end
        if requiere_aplicaciones && !%w[recibo_ingreso pago_suplidor_cheque pago_suplidor_fx pago_suplidor_local_mixto].include?(evento_key.to_s)
          raise ReglaIncompletaError, ['Las líneas por aplicación solo están habilitadas para recibos de ingreso.']
        end
        pagos_contexto = if requiere_pagos
          if previsualizacion && value(contexto, :borrador_recibo) == true
            validar_pagos_borrador!(contexto, origen_type, origen_id)
          else
            validar_pagos_persistidos!(origen_type, origen_id)
          end
        end
        detalles_contexto = if requiere_aplicaciones
          if previsualizacion && value(contexto, :borrador_recibo) == true
            validar_aplicaciones_borrador!(contexto, origen_type, origen_id)
          elsif evento_key.to_s == 'pago_suplidor_fx'
            lineas_pago = lineas.select { |linea| ambito(linea) == 'pago' }
            unless pagos_contexto.one? && pagos_contexto.first.forma_pago == 'Transferencia' && lineas_pago.one? &&
                value(lineas_pago.first, :selector_tipo) == 'cuenta_bancaria' &&
                value(lineas_pago.first, :selector_key) == 'banco_pago_suplidor_fx'
              raise ReglaIncompletaError, ['El pago FX a suplidor requiere una sola transferencia y una cuenta bancaria FX configurada.']
            end
            detalles_contexto = validar_aplicaciones_pago_suplidor!(contexto, origen_id)
          else
            validar_aplicaciones_persistidas!(contexto, origen_type, origen_id)
          end
        elsif requiere_detalles || es_factura
          detalles_persistidos = if evento_key.to_s == 'recepcion_compra'
            validar_detalles_recepcion_compra!(contexto, origen_type, origen_id)
          elsif es_detalle_conduce_cogs
            [validar_detalle_conduce_persistido!(contexto, origen_id, evento_key: evento_key)]
          else
            validar_detalles_persistidos!(contexto, origen_type, origen_id)
          end
          elegibles = detalles_persistidos.select { |detalle| detalle_contabilizable?(detalle) }
          if evento_key.to_s == 'factura_compra_desde_recepcion'
            factura = CabeceraFactura.find_by(id: origen_id) if es_factura
            asignaciones = detalles_persistidos.map(&:asignacion_recepcion_compra)
            unless factura&.persisted? && factura.tipo.to_s.casecmp('compra').zero? &&
                asignaciones.all? { |a| a&.persisted? && a.valor_funcional.to_d.positive? &&
                  a.recepcion_compra_detalle&.articulo_id == a.detalle_factura.articulo_id } &&
                asignaciones.sum { |a| a.valor_funcional.to_d }.round(6) == factura.total_factura.to_d.round(6) &&
                value(importes, :total).to_d.round(6) == factura.total_factura.to_d.round(6)
              raise ReglaIncompletaError, ['La factura no coincide con las asignaciones valorizadas de recepción.']
            end
          end
          if elegibles.empty?
            raise ReglaIncompletaError, ['La factura solo contiene líneas devueltas no defectuosas; el reverso debe registrarse mediante su flujo de nota de crédito.']
          end
          omitidos = Array(detalles_omitidos_ids).map(&:to_s)
          elegibles.reject { |detalle| omitidos.include?(detalle.id.to_s) }
        end
        if evento_key.to_s == 'pago_suplidor_local_mixto'
          evidencia = value(contexto, :pago_local_mixto)
          pago = PagoFactura.find_by(id: origen_id) if origen_type.to_s == 'PagoFactura'
          efectivo = value(importes, :monto_efectivo)
          transferencia = value(importes, :monto_transferencia)
          unless evidencia.is_a?(::PagoSuplidorLocalMixto) && evidencia.persisted? && pago&.id == evidencia.pago_factura_id &&
              efectivo && transferencia && BigDecimal(efectivo.to_s) == evidencia.monto_efectivo &&
              BigDecimal(transferencia.to_s) == evidencia.monto_transferencia &&
              evidencia.monto_efectivo + evidencia.monto_transferencia == BigDecimal(pago.total.to_s) &&
              value(importes, :deposito) && BigDecimal(value(importes, :deposito).to_s) == BigDecimal(pago.total.to_s)
            raise ReglaIncompletaError, ['Los importes del pago mixto no coinciden con su evidencia persistida.']
          end
        end
        if evento_key.to_s == 'liquidacion_tarjeta'
          evidencia = value(contexto, :liquidacion_tarjeta)
          bruto, comision, neto = %i[bruto_tarjeta comision_tarjeta neto_tarjeta].map { |k| value(importes, k) }
          unless evidencia.is_a?(::LiquidacionTarjeta) && evidencia.persisted? && origen_type.to_s == 'LiquidacionTarjeta' && origen_id.to_s == evidencia.id.to_s &&
              [bruto, comision, neto].none?(&:nil?) && BigDecimal(bruto.to_s) == evidencia.bruto &&
              BigDecimal(comision.to_s) == evidencia.comision && BigDecimal(neto.to_s) == evidencia.neto &&
              evidencia.bruto == evidencia.comision + evidencia.neto && evidencia.neto.positive? && evidencia.comision >= 0
            raise ReglaIncompletaError, ['Los importes no coinciden con la liquidación de tarjeta persistida.']
          end
        end
        if evento_key.to_s == 'descuento_cobro_cliente'
          ajuste = value(contexto, :ajuste_cobro)
          monto = value(importes, :monto_descuento_cobro)
          unless ajuste.is_a?(::AjusteCobroContable) && ajuste.persisted? && origen_type.to_s == 'AjusteCobroContable' &&
              origen_id.to_s == ajuste.id.to_s && monto && BigDecimal(monto.to_s).positive? && BigDecimal(monto.to_s) == ajuste.monto
            raise ReglaIncompletaError, ['El importe no coincide con el ajuste de cobro persistido.']
          end
        end
        if LineaPlantillaAsientoAutomatico::REGLAS_RETENCION.key?(evento_key.to_s)
          retencion = value(contexto, :retencion_aplicada)
          monto = value(importes, :monto_retencion)
          unless retencion.is_a?(::RetencionAplicadaContable) && retencion.persisted? &&
              origen_type.to_s == 'RetencionAplicadaContable' && origen_id.to_s == retencion.id.to_s &&
              evento_key.to_s == "retencion_#{retencion.tipo_tercero}" && monto &&
              BigDecimal(monto.to_s).positive? && BigDecimal(monto.to_s) == retencion.monto
            raise ReglaIncompletaError, ['El importe no coincide con la retención aplicada persistida.']
          end
        end
        if LineaPlantillaAsientoAutomatico::EVENTOS_ANTICIPO.include?(evento_key.to_s)
          anticipo = value(contexto, :anticipo)
          monto = value(importes, :monto_anticipo)
          movimiento = value(contexto, :aplicacion_anticipo) || value(contexto, :devolucion_anticipo)
          evidencia = movimiento || anticipo
          unless anticipo.is_a?(::AnticipoContable) && anticipo.persisted? && evidencia&.persisted? &&
              origen_type.to_s == evidencia.class.name && origen_id.to_s == evidencia.id.to_s &&
              monto && BigDecimal(monto.to_s).positive? && BigDecimal(monto.to_s) == evidencia.monto
            raise ReglaIncompletaError, ['El importe no coincide con el movimiento de anticipo persistido.']
          end
        end
        if requiere_pagos
          if evento_key.to_s == 'pago_suplidor_cheque'
            lineas_pago = lineas.select { |linea| ambito(linea) == 'pago' }
            unless pagos_contexto.one? && pagos_contexto.first.forma_pago == 'Cheque' && lineas_pago.one?
              raise ReglaIncompletaError, ['El pago a suplidor requiere un solo cheque y exactamente una contrapartida configurada.']
            end
          elsif evento_key.to_s == 'pago_suplidor_fx'
            lineas_pago = lineas.select { |linea| ambito(linea) == 'pago' }
            linea_banco_fx = lineas_pago.select do |linea|
              value(linea, :selector_tipo) == 'cuenta_bancaria' &&
                value(linea, :selector_key).to_s == 'banco_pago_suplidor_fx'
            end
            unless pagos_contexto.one? && pagos_contexto.first.forma_pago == 'Transferencia' &&
                lineas_pago.one? && linea_banco_fx.one?
              raise ReglaIncompletaError, ['El pago FX a suplidor requiere una transferencia y una única línea bancaria FX configurada.']
            end
          else
            if evento_key.to_s == 'recibo_ingreso' && value(contexto, :recibo_fx) == true
              lineas_fx = lineas.select { |linea| ambito(linea) == 'pago' && value(linea, :selector_key) == 'banco_recibo_fx' }
              unless pagos_contexto.any? && lineas_fx.one?
                raise ReglaIncompletaError, ['El cobro FX requiere tenders y una línea bancaria FX única en la plantilla.']
              end
            else
              formas_mapeadas = lineas.select { |linea| ambito(linea) == 'pago' && value(linea, :selector_tipo) == 'cuenta_forma_pago' }
                .map { |linea| value(linea, :selector_key).to_s }
              formas_usadas = pagos_contexto.select { |pago| BigDecimal(pago.monto.to_s).positive? }.map(&:forma_pago).uniq
              faltantes = formas_usadas - formas_mapeadas
              if faltantes.any?
                raise ReglaIncompletaError, ["Falta mapear una cuenta contable para estas formas de pago: #{faltantes.join(', ')}."]
              end
            end
          end
        end
        distribucion_compra = if FuenteAsientoInventarioCompra::EVENTOS_COMPRA.include?(evento_key.to_s) && es_factura
          factura_compra = CabeceraFactura.find_by(id: origen_id)
          raise ReglaIncompletaError, ['La compra de origen no existe.'] unless factura_compra
          Inventario::DistribucionAsientoCompra.new(factura: factura_compra, detalles: detalles_contexto,
            lineas: lineas, evento: evento_key).tap(&:validar!)
        end
        distribucion_nota_compra = if %w[nota_credito_compra_local nota_credito_compra_fx].include?(evento_key.to_s)
          nota = value(contexto, :nota_credito_compra)
          factura = value(contexto, :factura_origen)
          unless nota.is_a?(NotaCreditoCompra) && nota.persisted? && factura.is_a?(CabeceraFactura) &&
              factura.persisted? && nota.cabecera_factura_id == factura.id && origen_type.to_s == 'NotaCreditoCompra' &&
              origen_id.to_s == nota.id.to_s
            raise ReglaIncompletaError, ['La nota requiere una factura de origen persistida y vinculada.']
          end
          Inventario::DistribucionAsientoNotaCompra.new(nota: nota, factura: factura, detalles: detalles_contexto,
            lineas: lineas, evento: evento_key, importes_por_detalle: importes_por_detalle).tap(&:validar!)
        end
        propuesta_lineas = lineas.flat_map do |linea|
          next [] if distribucion_compra&.omitir_documento?(linea)
          next [] if distribucion_nota_compra&.omitir_documento?(linea)
          case ambito(linea)
          when 'detalle'
            detalles_contexto.map do |detalle|
              next if distribucion_compra && !distribucion_compra.incluir?(linea, detalle)
              next if distribucion_nota_compra && !distribucion_nota_compra.incluir?(linea, detalle)
              articulo = detalle.articulo
              valores_detalle = valor_importes_detalle(importes_por_detalle, detalle)
              valores_detalle = distribucion_compra.importes_para(linea, detalle, valores_detalle) if distribucion_compra
              valores_detalle = distribucion_nota_compra.importes_para(linea, detalle, valores_detalle) if distribucion_nota_compra
              monto = resolver_importe!(linea, importes, detalle, conversion_factor, valores_detalle)
              next if omitir_linea?(linea, monto)

              contexto_linea = contexto.merge(entidad: articulo, origen_detalle: detalle)
              if evento_key.to_s == 'factura_compra_desde_recepcion'
                contexto_linea = contexto_linea.merge(asignacion_recepcion_compra: detalle.asignacion_recepcion_compra)
              end
              crear_linea_propuesta(linea, monto, contexto_linea, origen_type, origen_id, evento_key)
            end.compact
          when 'pago'
            if value(linea, :selector_tipo) == 'cuenta_bancaria' && %w[banco_recibo_fx banco_pago_suplidor_fx].include?(value(linea, :selector_key).to_s)
              if evento_key.to_s == 'recibo_ingreso' && value(contexto, :recibo_fx) == true
                  tenders = Array(value(contexto, :tenders_recibo_fx))
                raise ReglaIncompletaError, ['Faltan los tenders FX persistidos.'] if tenders.empty?
                next tenders.map do |tender|
                  evidencia = {
                    fuente_tasa: 'recibo_fx', divisa_id: tender.divisa_id, es_moneda_funcional_snapshot: false,
                    tasa_cambio_id: tender.tasa_cambio_id, divisa_codigo_snapshot: tender.divisa_codigo_snapshot,
                    importe_divisa: tender.importe_divisa, tasa_aplicada: tender.tasa_aplicada,
                    fecha_tasa: tender.fecha_tasa, ajuste_redondeo_funcional: 0
                  }
                  contexto_linea = contexto.merge(tender_recibo_divisa: tender, cuenta_bancaria: tender.cuenta_bancaria,
                    origen_detalle: tender, evidencia_moneda_por_rol: { 'banco_recibo_fx' => evidencia })
                  crear_linea_propuesta(linea, tender.importe_funcional, contexto_linea, origen_type, origen_id, evento_key)
                end
              end
              monto = resolver_importe!(linea, importes, nil, BigDecimal('1'))
              next [] if omitir_linea?(linea, monto)

              [crear_linea_propuesta(linea, monto, contexto, origen_type, origen_id, evento_key)]
            elsif evento_key.to_s == 'recibo_ingreso' && value(contexto, :recibo_fx) == true
              next []
            else
            if evento_key.to_s == 'pago_suplidor_fx'
              monto = resolver_importe!(linea, importes, nil, BigDecimal('1'))
              next [] if omitir_linea?(linea, monto)

              [crear_linea_propuesta(linea, monto, contexto, origen_type, origen_id, evento_key)]
            else
            monto_pago = if evento_key.to_s == 'pago_suplidor_cheque'
              pagos_contexto.sum { |pago| BigDecimal(pago.monto.to_s) }
            else
              pagos_contexto.select { |pago| pago.forma_pago == value(linea, :selector_key) }
                .sum { |pago| BigDecimal(pago.monto.to_s) }
            end
            monto = resolver_importe!(linea, { monto_pago: monto_pago }, nil, conversion_factor)
            next [] if omitir_linea?(linea, monto)

            [crear_linea_propuesta(linea, monto, contexto, origen_type, origen_id, evento_key)]
            end
            end
          when 'aplicacion'
            if evento_key.to_s == 'recibo_ingreso' && value(contexto, :recibo_fx) == true &&
                !(value(linea, :selector_key) == 'cuenta_por_cobrar_fx' &&
                  value(linea, :importe_key) == 'valor_funcional_cxc_liberado')
              next []
            end
            detalles_contexto.map do |detalle|
              valores_detalle = valor_importes_detalle(importes_por_detalle, detalle)
              monto = resolver_importe!(linea, importes, detalle, conversion_factor, valores_detalle)
              next if omitir_linea?(linea, monto)

              factura_origen = detalle.cabecera_factura
              contexto_linea = contexto.merge(
                recibo: value(contexto, :recibo),
                entidad: value(contexto, :entidad),
                tercero: value(contexto, :tercero),
                origen_detalle: detalle,
                factura_origen: factura_origen
              )
              crear_linea_propuesta(linea, monto, contexto_linea, origen_type, origen_id, evento_key)
            end.compact
          else
            importe_documento = distribucion_compra&.importe_documento(linea) || distribucion_nota_compra&.importe_documento(linea)
            importes_linea = importe_documento.nil? ? importes : { itbis: importe_documento }
            monto = resolver_importe!(linea, importes_linea, nil, conversion_factor)
            next [] if omitir_linea?(linea, monto)

            [crear_linea_propuesta(linea, monto, contexto, origen_type, origen_id, evento_key)]
          end
        end

        raise ReglaIncompletaError, ['La expansión de reglas no produjo líneas de asiento.'] if propuesta_lineas.empty?
        propuesta_lineas.each_with_index { |linea, indice| linea[:orden] = indice + 1 }

        debitos = propuesta_lineas.sum { |linea| linea[:valor_debito] || BigDecimal('0') }
        creditos = propuesta_lineas.sum { |linea| linea[:valor_credito] || BigDecimal('0') }
        raise AsientoDesbalanceadoError, "La propuesta no está balanceada (débito #{debitos.to_s('F')}, crédito #{creditos.to_s('F')})." unless debitos == creditos

        propuesta = {
          evento_key: evento_key,
          origen_type: origen_type,
          origen_id: origen_id,
          revision: Integer(revision),
          plantilla_key: plantilla.key,
          plantilla_version: plantilla.version,
          fecha: fecha,
          total_debito: debitos,
          total_credito: creditos,
          lineas: propuesta_lineas
        }
        unless previsualizacion
          propuesta[:idempotency_key] = IdentidadEvento.clave(evento_key: evento_key, origen_type: origen_type, origen_id: origen_id, revision: revision)
          propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        end
        propuesta
      end

      private

      def validar_identidad_evento!(evento_key, origen_type, origen_id, revision)
        raise ArgumentError, 'evento_key es obligatorio.' if evento_key.blank?
        raise ArgumentError, 'origen_type y origen_id son obligatorios para la idempotencia.' if origen_type.blank? || origen_id.blank?
        IdentidadEvento.revision_entero!(revision)
      end

      def validar_detalles_recepcion_compra!(contexto, origen_type, origen_id)
        recepcion = value(contexto, :recepcion_compra)
        unless origen_type.to_s == 'RecepcionCompra' && recepcion.is_a?(RecepcionCompra) &&
            recepcion.persisted? && recepcion.id.to_s == origen_id.to_s
          raise ReglaIncompletaError, ['La recepción requiere un origen persistido y coincidente.']
        end
        detalles = recepcion.detalles.includes(:articulo).order(:id).to_a
        unless detalles.any? && detalles.all? { |d| d.persisted? && !d.has_changes_to_save? && d.articulo&.persisted? && d.valor_funcional.to_d.positive? }
          raise ReglaIncompletaError, ['La recepción no conserva sus detalles valorizados.']
        end
        if contexto_detalles_proporcionado?(contexto) && Array(value(contexto, :detalles)).map(&:id).sort != detalles.map(&:id).sort
          raise ReglaIncompletaError, ['Los detalles deben coincidir con la recepción completa.']
        end
        detalles
      end

      def condicion_credito?(condicion)
        condicion.to_s.strip.unicode_normalize(:nfkd).gsub(/\p{Mn}/, '').casecmp('credito').zero?
      end

      def ambito(linea)
        value(linea, :ambito).presence || 'documento'
      end

      def resolver_importe!(linea, importes, detalle = nil, conversion_factor = BigDecimal('1'), valores_detalle = nil)
        fuente = value(linea, :importe_key).to_s
        if fuente == 'ganancia_perdida_realizada'
          diferencia_cruda = value(importes, :diferencia_realizada)
          diferencia = begin
            diferencia_cruda.blank? ? BigDecimal('0') : BigDecimal(diferencia_cruda.to_s)
          rescue ArgumentError, TypeError, FloatDomainError
            raise ReglaIncompletaError, ['La diferencia realizada no es un importe decimal válido.']
          end
          raise ReglaIncompletaError, ['La diferencia realizada debe ser finita.'] unless diferencia.finite?

          monto = case value(linea, :selector_key).to_s
          when 'ganancia_realizada'
            valor_explicito = value(importes, :ganancia_realizada)
            valor_explicito.nil? ? [diferencia, BigDecimal('0')].max : BigDecimal(valor_explicito.to_s)
          when 'perdida_realizada'
            valor_explicito = value(importes, :perdida_realizada)
            valor_explicito.nil? ? [-diferencia, BigDecimal('0')].max : BigDecimal(valor_explicito.to_s)
          else
            raise ReglaIncompletaError, ["El rol #{value(linea, :selector_key)} no corresponde a ganancia o pérdida FX."]
          end
          return BigDecimal('0') if monto.zero? && value(linea, :omitir_si_cero) == true
          raise ReglaIncompletaError, ["El importe de la línea #{value(linea, :orden)} debe ser mayor que cero."] unless monto.positive? || (monto.zero? && value(linea, :omitir_si_cero) == true)

          return monto
        end
        monto = @importe_resolver.resolver(
          key: value(linea, :importe_key), importes: importes, orden: value(linea, :orden), detalle: detalle,
          valores_detalle: valores_detalle,
          omitir_si_cero: value(linea, :omitir_si_cero) == true
        )
        importe_ya_funcional = fuente.start_with?('valor_funcional') ||
          %w[wac_devolucion_compra diferencia_wac_debito diferencia_wac_credito cargo_no_recuperado_compra].include?(fuente)
        monto *= importe_ya_funcional ? BigDecimal('1') : conversion_factor
        if monto.zero? && value(linea, :omitir_si_cero) == true
          return BigDecimal('0')
        end
        raise ReglaIncompletaError, ["El importe de la línea #{value(linea, :orden)} debe ser mayor que cero."] unless monto.positive?

        monto
      end

      def valor_importes_detalle(importes_por_detalle, detalle)
        return nil unless importes_por_detalle.respond_to?(:key?)

        clave_compuesta = "#{detalle.class.base_class.name}:#{detalle.id}"
        importes_por_detalle[clave_compuesta] || importes_por_detalle[clave_compuesta.to_sym] ||
          importes_por_detalle[detalle.id.to_s] || importes_por_detalle[detalle.id]
      end

      def validar_factor_conversion!(factor)
        decimal = BigDecimal(factor.to_s)
        unless decimal.finite? && decimal.positive?
          raise ReglaIncompletaError, ['El factor histórico de conversión a moneda funcional debe ser finito y mayor que cero.']
        end
        decimal
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['El factor histórico de conversión a moneda funcional no es válido.']
      end

      def omitir_linea?(linea, monto)
        monto.zero? && value(linea, :omitir_si_cero) == true
      end

      def validar_detalles_persistidos!(contexto, origen_type, origen_id)
        return validar_detalles_produccion_persistidos!(contexto, origen_id) if origen_type.to_s == 'Produccion'
        return validar_detalles_nota_compra_persistidos!(contexto, origen_id) if origen_type.to_s == 'NotaCreditoCompra'
        unless origen_type.to_s == 'CabeceraFactura'
          raise ReglaIncompletaError, ['Las reglas por detalle requieren que el origen sea una factura persistida.']
        end

        factura = CabeceraFactura.find_by(id: origen_id)
        raise ReglaIncompletaError, ['La factura de origen no existe o no está persistida.'] unless factura&.persisted?

        detalles_persistidos = factura.detalle_facturas.includes(:articulo).to_a
        raise ReglaIncompletaError, ['La factura de origen no tiene detalles persistidos.'] if detalles_persistidos.empty?

        if contexto_detalles_proporcionado?(contexto)
          detalles = Array(value(contexto, :detalles))
          detalles.each do |detalle|
            unless detalle.is_a?(DetalleFactura) && detalle.persisted? && detalle.id.present? && !detalle.has_changes_to_save?
              raise ReglaIncompletaError, ['Las reglas por detalle requieren detalles de factura persistidos en el servidor.']
            end
            if detalle.cabecera_factura_id.to_s != origen_id.to_s
              raise ReglaIncompletaError, "El detalle #{detalle.id} no pertenece a la factura de origen #{origen_id}."
            end
          end

          ids_provistos = detalles.map { |detalle| detalle.id.to_s }
          if ids_provistos.uniq.length != ids_provistos.length
            raise ReglaIncompletaError, ['La lista de detalles de factura contiene IDs duplicados.']
          end

          ids_persistidos = detalles_persistidos.map { |detalle| detalle.id.to_s }
          unless ids_provistos.sort == ids_persistidos.sort
            raise ReglaIncompletaError, ['La lista de detalles debe incluir exactamente todos los detalles actuales de la factura.']
          end
        end

        detalles_persistidos.each do |detalle|
          unless detalle.cabecera_factura_id.to_s == factura.id.to_s && detalle.persisted? && !detalle.has_changes_to_save?
            raise ReglaIncompletaError, ["El detalle #{detalle.id} no pertenece a la factura persistida de origen."]
          end

          articulo = detalle.articulo
          unless articulo.is_a?(Articulo) && articulo.persisted? && articulo.id.present? && !articulo.has_changes_to_save?
            raise ReglaIncompletaError, ["El detalle #{detalle.id} no tiene un artículo persistido válido."]
          end
        end
        detalles_persistidos
      end

      def validar_detalles_nota_compra_persistidos!(contexto, origen_id)
        nota = NotaCreditoCompra.includes(detalles: [:detalle_factura]).find_by(id: origen_id)
        raise ReglaIncompletaError, ['La nota de crédito de compra no existe o no está persistida.'] unless nota&.persisted?
        detalles = nota.detalles.to_a
        raise ReglaIncompletaError, ['La nota no tiene detalles persistidos para generar componentes contables.'] if detalles.empty?
        detalles.each do |detalle|
          unless detalle.persisted? && !detalle.has_changes_to_save? && detalle.detalle_factura&.cabecera_factura_id == nota.cabecera_factura_id
            raise ReglaIncompletaError, ['La nota contiene un detalle que no pertenece a su factura de origen.']
          end
        end
        detalles
      end

      def validar_detalles_produccion_persistidos!(contexto, origen_id)
        produccion = Produccion.includes(detalles_produccion: [:articulo, { ingredientes_produccion: :articulo }]).find_by(id: origen_id)
        raise ReglaIncompletaError, ['La producción de origen no existe o no está persistida.'] unless produccion&.persisted?

        productos = produccion.detalles_produccion.to_a
        ingredientes = productos.flat_map { |detalle| detalle.ingredientes_produccion.to_a }
        esperados = productos + ingredientes
        raise ReglaIncompletaError, ['La producción debe tener productos terminados e ingredientes persistidos.'] if productos.empty? || ingredientes.empty?
        esperados.each do |detalle|
          articulo = detalle.articulo
          unless detalle.persisted? && !detalle.has_changes_to_save? && articulo&.persisted? && !articulo.has_changes_to_save?
            raise ReglaIncompletaError, ['La producción tiene un detalle o artículo sin persistir o modificado.']
          end
          if detalle.is_a?(DetalleProduccionIngrediente) && detalle.detalle_produccion&.produccion_id != produccion.id
            raise ReglaIncompletaError, ['Un ingrediente no pertenece a la producción de origen.']
          end
        end

        if contexto_detalles_proporcionado?(contexto)
          provistos = Array(value(contexto, :detalles))
          identidad = ->(detalle) { [detalle.class.base_class.name, detalle.id.to_s] }
          ids_provistos = provistos.map { |detalle| identidad.call(detalle) }
          ids_esperados = esperados.map { |detalle| identidad.call(detalle) }
          unless ids_provistos.uniq.length == ids_provistos.length && ids_provistos.sort == ids_esperados.sort
            raise ReglaIncompletaError, ['El asiento debe abarcar exactamente los productos terminados e ingredientes de la producción.']
          end
        end
        esperados
      end

      def validar_detalle_conduce_persistido!(contexto, origen_id, evento_key:)
        detalle = DetalleConduce.includes(:articulo, :cabecera_conduce, detalle_factura: :cabecera_factura).find_by(id: origen_id)
        factura = detalle&.detalle_factura&.cabecera_factura
        detalle_base_valido = detalle&.persisted? && detalle.id.to_s == origen_id.to_s &&
          detalle.articulo&.persisted? && detalle.cabecera_conduce&.persisted? && detalle.cabecera_conduce.estado? &&
          Inventario::MovimientoFisico.inventariable?(detalle.articulo) &&
          detalle.cantidad_en_unidades.to_d.positive?
        independiente_al_conducir = detalle_base_valido && detalle.detalle_factura_id.nil? &&
          detalle.evento_salida_factura_adelantada.blank? &&
          detalle.cogs_conduce_independiente_snapshot == 'al_conducir' &&
          detalle.contabilidad_habilitada_snapshot == true &&
          Inventario::ConducesIndependientesDisponibles.fuentes_exactas?(detalle) == [true, true]
        independiente_al_facturar = detalle_base_valido && detalle.detalle_factura_id.nil? &&
          detalle.evento_salida_factura_adelantada.blank? &&
          detalle.cogs_conduce_independiente_snapshot == 'al_facturar' &&
          detalle.contabilidad_habilitada_snapshot == true &&
          salida_despacho_al_facturar_exacta?(detalle)
        adelantada = detalle_base_valido && detalle.detalle_factura&.persisted? &&
          detalle.detalle_factura.articulo_id == detalle.articulo_id &&
          detalle.evento_salida_factura_adelantada == 'al_conducir' && factura&.persisted? && factura.estado? &&
          factura.is_adelantada? && factura.tipo.to_s.downcase == 'venta' &&
          factura.evento_salida_factura_adelantada == 'al_conducir' &&
          detalle.contabilidad_habilitada_snapshot == true
        unless independiente_al_conducir || independiente_al_facturar || adelantada
          raise ReglaIncompletaError, ['El COGS por detalle requiere un despacho activo con salida física y WAC exactas, snapshot contable activo y política al_conducir independiente o vínculo explícito a una factura adelantada al_conducir.']
        end

        if independiente_al_facturar && evento_key.to_s != 'conduce_independiente_costo_diferido'
          raise ReglaIncompletaError, ['La salida al_facturar requiere el evento de costo diferido, no el COGS directo.']
        end
        if independiente_al_conducir && evento_key.to_s == 'conduce_independiente_costo_diferido'
          raise ReglaIncompletaError, ['El evento de costo diferido solo aplica a conduces al_facturar.']
        end

        if contexto_detalles_proporcionado?(contexto)
          detalles = Array(value(contexto, :detalles))
          unless detalles.one? && detalles.first.is_a?(DetalleConduce) && detalles.first.id == detalle.id && !detalles.first.has_changes_to_save?
            raise ReglaIncompletaError, ['El contexto del COGS por conduce debe contener exactamente su detalle persistido.']
          end
        end
        detalle
      end

      def salida_despacho_al_facturar_exacta?(detalle)
        conduce = detalle.cabecera_conduce
        fisicos = MovimientosInventario.where(
          origen_type: 'CabeceraConduce', origen_id: conduce.id, origen_detalle_type: 'DetalleConduce',
          origen_detalle_id: detalle.id, articulo_id: detalle.articulo_id
        ).to_a
        wac = MovimientoInventarioValorizado.where(
          origen_type: 'CabeceraConduce', origen_id: conduce.id, origen_detalle_type: 'DetalleConduce',
          origen_detalle_id: detalle.id, articulo_id: detalle.articulo_id, tipo: 'venta', direccion: 'salida'
        ).to_a
        fisicos.one? && fisicos.first.evento == 'conduce_salida' && fisicos.first.reversa_de_id.nil? &&
          !fisicos.first.reversa && OperadoresMovimiento.return_operador(fisicos.first.accion) == '-' &&
          fisicos.first.cantidad_en_unidades.to_d == detalle.cantidad_en_unidades.to_d &&
          wac.one? && wac.first.reversa_de_id.nil? && !wac.first.reverso &&
          wac.first.cantidad_base.to_d == detalle.cantidad_en_unidades.to_d && wac.first.valor_funcional.to_d.positive?
      end

      def validar_pagos_persistidos!(origen_type, origen_id)
        if origen_type.to_s == 'PagoFactura'
          pago = PagoFactura.find_by(id: origen_id)
          raise ReglaIncompletaError, ['El pago a suplidor no existe o no está persistido.'] unless pago&.persisted?
          pagos = pago.metodos_de_pago.order(:id).to_a
          total_documento = BigDecimal(pago.total.to_s).round(2)
          mensaje = 'El método de pago del cheque debe coincidir con el total aplicado.'
        elsif origen_type.to_s == 'RecibosIngreso'
          recibo = RecibosIngreso.find_by(id: origen_id)
          raise ReglaIncompletaError, ['El recibo de ingreso no existe o no está persistido.'] unless recibo&.persisted?
          pagos = recibo.metodos_de_pago.order(:id).to_a
          total_documento = BigDecimal(recibo.total.to_s).round(2)
          mensaje = 'Los métodos de pago del recibo deben sumar exactamente el total aplicado.'
        elsif origen_type.to_s == 'CabeceraFactura'
          factura = CabeceraFactura.find_by(id: origen_id)
          unless factura&.persisted? && %w[venta compra].include?(factura.tipo.to_s.downcase) && factura.condicion.to_s.casecmp('Contado').zero?
            raise ReglaIncompletaError, ['Las formas de pago requieren una factura de contado persistida.']
          end
          pagos = factura.metodos_de_pago.order(:id).to_a
          total_documento = BigDecimal(factura.total_factura.to_s).round(2)
          mensaje = 'Los pagos de la factura de contado deben sumar exactamente el total; registre el cambio antes de contabilizar.'
        else
          raise ReglaIncompletaError, ['Las líneas por forma de pago requieren una factura de contado o recibo persistido.']
        end

        raise ReglaIncompletaError, ['El documento no tiene formas de pago persistidas.'] if pagos.empty?
        pagos.each do |pago|
          unless MetodoDePago::FORMAS_PERMITIDAS.include?(pago.forma_pago) && pago.monto.present? && BigDecimal(pago.monto.to_s).finite? && !BigDecimal(pago.monto.to_s).negative?
            raise ReglaIncompletaError, ['El documento contiene una forma de pago o un importe inválido.']
          end
        end

        total_pagado = pagos.sum { |pago| BigDecimal(pago.monto.to_s) }.round(2)
        raise ReglaIncompletaError, [mensaje] unless total_pagado == total_documento
        pagos
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['El documento contiene un importe de pago no válido.']
      end

      def validar_aplicaciones_persistidas!(contexto, origen_type, origen_id)
        if origen_type.to_s == 'PagoFactura'
          return validar_aplicaciones_pago_suplidor!(contexto, origen_id)
        end
        unless origen_type.to_s == 'RecibosIngreso'
          raise ReglaIncompletaError, ['Las aplicaciones requieren un recibo de ingreso o pago a suplidor persistido.']
        end

        recibo = RecibosIngreso.includes(detalle_recibos: :cabecera_factura).find_by(id: origen_id)
        raise ReglaIncompletaError, ['El recibo de ingreso no existe o no está persistido.'] unless recibo&.persisted?
        cliente = recibo.cliente
        raise ReglaIncompletaError, ['El recibo debe tener un cliente persistido.'] unless cliente&.persisted?

        detalles = recibo.detalle_recibos.order(:id).to_a
        raise ReglaIncompletaError, ['El recibo no tiene aplicaciones persistidas a facturas.'] if detalles.empty?
        if contexto_detalles_proporcionado?(contexto)
          provistos = Array(value(contexto, :detalles))
          ids = provistos.map { |detalle| value(detalle, :id).to_s }
          esperados = detalles.map { |detalle| detalle.id.to_s }
          raise ReglaIncompletaError, ['Las aplicaciones del contexto no coinciden con las del recibo.'] unless ids.uniq.length == ids.length && ids.sort == esperados.sort
        end

        total_depositos = BigDecimal('0')
        total_moras = BigDecimal('0')
        detalles.each do |detalle|
          unless detalle.persisted? && detalle.recibos_ingreso_id.to_s == recibo.id.to_s && !detalle.has_changes_to_save?
            raise ReglaIncompletaError, ['El recibo contiene una aplicación no persistida o modificada.']
          end
          factura = detalle.cabecera_factura
          unless factura&.persisted? && factura.estado && factura.cliente_id.to_s == cliente.id.to_s
            raise ReglaIncompletaError, ['Cada aplicación del recibo debe pertenecer a una factura activa del mismo cliente.']
          end
          deposito = BigDecimal((detalle.deposito || 0).to_s)
          mora = BigDecimal((detalle.mora || 0).to_s)
          unless deposito.finite? && mora.finite? && !deposito.negative? && !mora.negative? && (deposito + mora).positive?
            raise ReglaIncompletaError, ['Una aplicación del recibo tiene importes inválidos.']
          end
          balance_anterior = BigDecimal((detalle.balance_anterior_factura || '').to_s)
          unless balance_anterior.finite? && !balance_anterior.negative? && deposito <= balance_anterior
            raise ReglaIncompletaError, ['El depósito aplicado no puede superar el balance histórico de la factura.']
          end
          total_depositos += deposito
          total_moras += mora
        end

        if total_depositos.round(2) != BigDecimal((recibo.bruto || 0).to_s).round(2) ||
           total_moras.round(2) != BigDecimal((recibo.mora || 0).to_s).round(2) ||
           (total_depositos + total_moras).round(2) != BigDecimal(recibo.total.to_s).round(2)
          raise ReglaIncompletaError, ['Los detalles aplicados del recibo no cuadran con su bruto, mora y total.']
        end
        detalles
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['El recibo contiene una aplicación con importes no válidos.']
      end

      def validar_aplicaciones_pago_suplidor!(contexto, origen_id)
        pago = PagoFactura.includes(pago_factura_detalles: :cabecera_factura).find_by(id: origen_id)
        raise ReglaIncompletaError, ['El pago a suplidor no existe o no está persistido.'] unless pago&.persisted?
        suplidor = pago.suplidor
        raise ReglaIncompletaError, ['El pago debe tener un suplidor persistido.'] unless suplidor&.persisted?
        detalles = pago.pago_factura_detalles.order(:id).to_a
        raise ReglaIncompletaError, ['El pago no tiene aplicaciones persistidas a facturas.'] if detalles.empty?
        if contexto_detalles_proporcionado?(contexto)
          provistos = Array(value(contexto, :detalles))
          ids = provistos.map { |detalle| value(detalle, :id).to_s }
          esperados = detalles.map { |detalle| detalle.id.to_s }
          raise ReglaIncompletaError, ['Las aplicaciones no coinciden con las del pago.'] unless ids.uniq.length == ids.length && ids.sort == esperados.sort
        end

        total = BigDecimal('0')
        detalles.each do |detalle|
          factura = detalle.cabecera_factura
          monto = BigDecimal((detalle.deposito || 0).to_s)
          anterior = BigDecimal((detalle.balance_anterior_factura || '').to_s)
          moneda_valida = if value(contexto, :pago_fx) == true
            factura&.divisa&.estado? && !factura.divisa.is_principal
          else
            factura&.divisa&.estado? && factura.divisa.is_principal
          end
          unless detalle.persisted? && !detalle.has_changes_to_save? && factura&.persisted? && factura.estado &&
              factura.tipo.to_s.downcase == 'compra' && condicion_credito?(factura.condicion) &&
              factura.suplidor_id.to_s == suplidor.id.to_s && moneda_valida &&
              monto.finite? && monto.positive? && anterior.finite? && monto <= anterior
            mensaje = value(contexto, :pago_fx) == true ?
              'Cada aplicación debe pagar una factura extranjera, activa, a crédito y del mismo suplidor, sin exceder su saldo histórico.' :
              'Cada aplicación debe pagar una factura local, activa, a crédito y del mismo suplidor, sin exceder su saldo histórico.'
            raise ReglaIncompletaError, [mensaje]
          end
          total += monto
        end
        raise ReglaIncompletaError, ['Las aplicaciones no coinciden con el total del pago.'] unless total.round(2) == BigDecimal(pago.total.to_s).round(2)
        detalles
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['El pago contiene importes de aplicación no válidos.']
      end

      def validar_aplicaciones_borrador!(contexto, origen_type, origen_id)
        recibo = value(contexto, :recibo_borrador)
        unless origen_type.to_s == 'RecibosIngreso' && origen_id.to_s == 'borrador' &&
            recibo.is_a?(RecibosIngreso) && recibo.new_record? && recibo.cliente&.persisted?
          raise ReglaIncompletaError, ['El asiento preliminar requiere un borrador de recibo válido y un cliente persistido.']
        end

        detalles = recibo.detalle_recibos.to_a
        raise ReglaIncompletaError, ['El recibo preliminar no tiene facturas aplicadas.'] if detalles.empty?
        ids = detalles.map { |detalle| detalle.id.to_s }
        raise ReglaIncompletaError, ['Las facturas aplicadas del borrador están duplicadas.'] unless ids.uniq.length == ids.length

        total_depositos = BigDecimal('0')
        total_moras = BigDecimal('0')
        detalles.each do |detalle|
          factura = detalle.cabecera_factura
          unless detalle.new_record? && factura&.persisted? && factura.estado &&
              factura.tipo.to_s.downcase == 'venta' && factura.cliente_id.to_s == recibo.cliente_id.to_s
            raise ReglaIncompletaError, ['Cada aplicación del borrador debe apuntar a una factura de venta activa del mismo cliente.']
          end

          deposito = BigDecimal((detalle.deposito || 0).to_s)
          mora = BigDecimal((detalle.mora || 0).to_s)
          balance = BigDecimal((factura.balance || 0).to_s)
          unless deposito.finite? && mora.finite? && balance.finite? && !deposito.negative? && !mora.negative? &&
              (deposito + mora).positive? && deposito <= balance
            raise ReglaIncompletaError, ['El depósito debe ser válido y no superar el balance actual de la factura; la aplicación debe tener depósito o mora.']
          end
          detalle.balance_anterior_factura = balance
          total_depositos += deposito
          total_moras += mora
        end

        unless total_depositos.round(2) == BigDecimal((recibo.bruto || 0).to_s).round(2) &&
            total_moras.round(2) == BigDecimal((recibo.mora || 0).to_s).round(2) &&
            (total_depositos + total_moras).round(2) == BigDecimal(recibo.total.to_s).round(2)
          raise ReglaIncompletaError, ['Las aplicaciones preliminares no coinciden con el bruto, la mora y el total del recibo.']
        end

        detalles
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['El borrador contiene importes de aplicación no válidos.']
      end

      def validar_pagos_borrador!(contexto, origen_type, origen_id)
        recibo = value(contexto, :recibo_borrador)
        pagos = Array(value(contexto, :pagos))
        unless origen_type.to_s == 'RecibosIngreso' && origen_id.to_s == 'borrador' &&
            recibo.is_a?(RecibosIngreso) && recibo.new_record?
          raise ReglaIncompletaError, ['Las formas de pago preliminares requieren un borrador de recibo válido.']
        end
        raise ReglaIncompletaError, ['El borrador no tiene formas de pago.'] if pagos.empty?

        pagos.each do |pago|
          monto = BigDecimal(pago.monto.to_s)
          unless MetodoDePago::FORMAS_PERMITIDAS.include?(pago.forma_pago) && monto.finite? && !monto.negative?
            raise ReglaIncompletaError, ['El borrador contiene una forma de pago o importe no válido.']
          end
        end
        total = pagos.sum { |pago| BigDecimal(pago.monto.to_s) }.round(2)
        raise ReglaIncompletaError, ['Las formas de pago deben sumar exactamente el total del recibo.'] unless total == BigDecimal(recibo.total.to_s).round(2)

        pagos
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['El borrador contiene importes de pago no válidos.']
      end

      def contexto_detalles_proporcionado?(contexto)
        (contexto.is_a?(Hash) || contexto.respond_to?(:key?)) &&
          (contexto.key?(:detalles) || contexto.key?('detalles'))
      end

      def detalle_contabilizable?(detalle)
        !(value(detalle, :is_devuelto) == true && value(detalle, :is_defectuoso) != true)
      end

      def crear_linea_propuesta(linea, monto, contexto_linea, origen_type, origen_id, evento_key)
        resultado = @cuenta_resolver.resolver(linea, contexto_linea)
        cuenta = resultado.fetch(:cuenta)
        rol_semantico = rol_contable_linea(linea, evento_key)
        evidencia_por_rol = value(contexto_linea, :evidencia_moneda_por_rol) || {}
        evidencia_moneda = rol_semantico.present? ?
          (value(evidencia_por_rol, rol_semantico.to_sym) || value(evidencia_por_rol, rol_semantico)) : nil
        if (evento_key.to_s == 'pago_suplidor_fx' && rol_semantico == 'cuenta_por_pagar_fx') ||
            (evento_key.to_s == 'recibo_ingreso' && rol_semantico == 'cuenta_por_cobrar_fx')
          detalle_id = value(contexto_linea, :origen_detalle)&.id
          evidencia_por_detalle = value(contexto_linea, :evidencia_moneda_por_detalle) || {}
          evidencia_moneda = value(evidencia_por_detalle, detalle_id.to_s) || value(evidencia_por_detalle, detalle_id)
        end
        # Keep the ledger/reporting role stable while the FX template distinguishes
        # the book-value CxC line from the legacy nominal application line.
        rol = rol_semantico == 'cuenta_por_cobrar_fx' ? 'cuenta_por_cobrar' : rol_semantico
        factura_fx = value(contexto_linea, :factura_fx)
        if evidencia_moneda.nil? && factura_fx && evento_key.to_s == 'factura_venta_credito'
          evidencia_moneda = Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new.evidencia_para_linea(
            linea: linea,
            factura: factura_fx,
            detalle: value(contexto_linea, :origen_detalle)
          )
        end
        es_banco_liquidacion_cheque = evento_key.to_s == 'liquidacion_suplidor_cheque' &&
          rol == 'banco_cheque_liquidacion'
        es_banco_recibo_fx = evento_key.to_s == 'recibo_ingreso' &&
          value(contexto_linea, :recibo_fx) == true && rol == 'banco_recibo_fx'
        tercero = es_banco_liquidacion_cheque ? {} : (value(contexto_linea, :tercero) || {})
        origen_detalle = value(contexto_linea, :origen_detalle) || {}
        entidad = if es_banco_liquidacion_cheque || es_banco_recibo_fx
          value(contexto_linea, :cuenta_bancaria)
        else
          value(contexto_linea, :entidad)
        end
        entidades_por_rol = value(contexto_linea, :entidad_por_rol) || {}
        entidad = value(entidades_por_rol, rol&.to_sym) || value(entidades_por_rol, rol) || entidad
        tercero_type, tercero_id = identity(tercero)
        origen_detalle_type, origen_detalle_id = identity(origen_detalle)
        entidad_type, entidad_id = identity(entidad)
        lado = value(linea, :lado)
        if value(contexto_linea, :invertir_asiento) == true
          lado = lado == 'debito' ? 'credito' : 'debito'
        end
        propuesta = {
          orden: value(linea, :orden),
          concepto: value(linea, :concepto),
          cuenta_contable_auxiliar_id: cuenta.id,
          cuenta_contable_control_id: cuenta.cuenta_control_id,
          valor_debito: lado == 'debito' ? monto : nil,
          valor_credito: lado == 'credito' ? monto : nil,
          cuenta_comun: resultado[:cuenta_comun] == true,
          forma_pago: value(linea, :selector_tipo) == 'cuenta_forma_pago' ? value(linea, :selector_key) : nil,
          rol_contable: rol,
          tercero_type: tercero_type,
          tercero_id: tercero_id,
          origen_type: origen_type,
          origen_id: origen_id,
          origen_detalle_type: origen_detalle_type,
          origen_detalle_id: origen_detalle_id,
          entidad_type: entidad_type,
          entidad_id: entidad_id
        }
        if evidencia_moneda.present?
          propuesta[:plantilla_linea_id] = value(linea, :id)
          propuesta[:evidencia_moneda] = evidencia_moneda
        end
        propuesta
      end

      def rol_contable_linea(linea, evento_key)
        linea.rol_contable_semantico(evento_key)
      end

      def value(hash, key)
        return nil if hash.nil?
        return hash[key] || hash[key.to_s] if hash.is_a?(Hash) || hash.respond_to?(:to_unsafe_h)
        return hash.public_send(key) if hash.respond_to?(key)

        nil
      end

      def identity(value)
        return [nil, nil] if value.nil?
        if value.is_a?(Hash) || value.respond_to?(:to_unsafe_h)
          [self.value(value, :type), self.value(value, :id)]
        elsif value.respond_to?(:id)
          model = value.class.respond_to?(:base_class) ? value.class.base_class : value.class
          [model.name, value.id]
        else
          [nil, nil]
        end
      end

    end
  end
end
