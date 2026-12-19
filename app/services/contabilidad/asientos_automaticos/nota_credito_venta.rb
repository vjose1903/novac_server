require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class NotaCreditoVenta
      EVENTO_KEY = 'nota_credito_venta'.freeze
      EVENTO_FACTURA_CREDITO = 'factura_venta_credito'.freeze
      ROLES = %w[ingreso_ventas descuento_ventas itbis_ventas cuenta_por_cobrar costo_ventas inventario].freeze
      LADOS_NOTA = {
        'ingreso_ventas' => 'debito',
        'descuento_ventas' => 'credito',
        'itbis_ventas' => 'debito',
        'cuenta_por_cobrar' => 'credito',
        'costo_ventas' => 'credito',
        'inventario' => 'debito'
      }.freeze

      EVENTO_REVERSA_KEY = 'nota_credito_venta_reversion'.freeze
      EVENTO_CONTADO = 'nota_credito_venta_contado'.freeze
      EVENTO_REVERSA_CONTADO = 'nota_credito_venta_contado_reversion'.freeze

      def validar!(nota:, preflight: false, asignaciones_faltantes: nil, post_proceso: false)
        return true unless nota_credito?(nota)

        validar_gate_al_facturar!(nota)
        SaldoFavorNotaVentaContado.new.validar!(nota) if system_has_contabilidad == true && SaldoFavorNotaVentaContado.aplica?(nota)
        if NotaCreditoVentaFx.aplica?(nota) && system_has_contabilidad != true
          raise ReglaIncompletaError, ['Las notas de ventas FX requieren contabilidad y subledger activos.']
        end
        # En FX el retorno ya está registrado cuando se construye el posting.
        # La propuesta coteja su movimiento WAC sin volver a sumar la cantidad.
        unless post_proceso && NotaCreditoVentaFx.aplica?(nota)
          validar_devoluciones_wac!(nota, asignaciones_faltantes: asignaciones_faltantes)
        end
        return true unless system_has_contabilidad == true || requiere_cogs_por_despacho?(nota)

        contexto!(nota)
        plantilla = plantilla_vigente!(nota)
        if NotaCreditoVentaFx.aplica?(nota)
          NotaCreditoVentaFx.new.propuesta!(nota, plantilla)
          if nota.facturas_aplicadas.any? { |a| a.detalles_facturas_notas.any? { |d| d.cantidad_en_unidades.to_d.positive? && Inventario::MovimientoFisico.inventariable?(d.articulo) } }
            validar_roles_costo_fx!(plantilla)
          end
          PeriodoFiscal.with_open_period_for!(nota.fecha_equivalente.to_date)
          return true
        end
        validar_detalles!(nota, plantilla: plantilla, asignaciones_faltantes: asignaciones_faltantes)
        PeriodoFiscal.with_open_period_for!(nota.fecha_equivalente.to_date)
        construir_propuesta!(nota, plantilla) unless preflight
        true
      rescue PeriodoFiscal::PeriodoCerradoError, NotaCreditoVentaFx::Error, SaldoFavorNotaVentaContado::Error => error
        raise ReglaIncompletaError, [error.message]
      end

      def procesar!(nota:, usuario_creador_id:)
        return nil unless nota_credito?(nota)
        validar_gate_al_facturar!(nota)
        return nil unless system_has_contabilidad == true || requiere_cogs_por_despacho?(nota)

        validar!(nota: nota, post_proceso: true)
        plantilla = plantilla_vigente!(nota)
        fx = NotaCreditoVentaFx.aplica?(nota) ? NotaCreditoVentaFx.new : nil
        propuesta = fx ? fx.propuesta!(nota, plantilla, incluir_costos: true) : construir_propuesta!(nota, plantilla)
        asiento = Persistidor.new.procesar(
          propuesta: propuesta,
          usuario_creador_id: usuario_creador_id,
          comentario: "Nota de crédito de venta ##{nota.id}"
        )
        fx&.registrar_partida!(nota, asiento)
        SaldoFavorNotaVentaContado.new.registrar!(nota, asiento) if SaldoFavorNotaVentaContado.aplica?(nota)
        asiento
      rescue NotaCreditoVentaFx::Error, SaldoFavorNotaVentaContado::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
        raise ReglaIncompletaError, [error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message]
      end

      def revertir!(nota:, fecha_efectiva:, motivo:, actor:)
        validar_gate_al_facturar!(nota)
        contado = SaldoFavorNotaVentaContado.aplica?(nota)
        evento_key = contado ? EVENTO_CONTADO : EVENTO_KEY
        reversa_key = contado ? EVENTO_REVERSA_CONTADO : EVENTO_REVERSA_KEY
        evento_original = ContabilizacionAutomatica.lock.find_by(
          evento_key: evento_key, origen_type: 'Nota', origen_id: nota.id, revision: 1, estado: 'procesada'
        )
        return nil unless evento_original
        saldo = SaldoFavorNotaVentaContado.new.validar_reversa!(nota, fecha_efectiva.to_date) if contado
        raise ReglaIncompletaError, ['La nota ya tiene un asiento compensatorio de reversa.'] if ContabilizacionAutomatica.exists?(
          evento_key: reversa_key, origen_type: 'Nota', origen_id: nota.id, revision: 1
        )

        asiento_original = evento_original.cabeza_asiento_contable
        unless evento_original.procesada_historicamente? && asiento_original&.persisted? && asiento_original.estado && asiento_original.is_validated
          raise ReglaIncompletaError, ['El asiento original de la nota no está activo y validado; no se puede revertir.']
        end
        lineas_originales = asiento_original.detalles_asientos_contables.order(:id).to_a
        raise ReglaIncompletaError, ['El asiento original de la nota no tiene líneas para revertir.'] if lineas_originales.empty?
        PeriodoFiscal.with_open_period_for!(fecha_efectiva.to_date)

        lineas = lineas_originales.map.with_index do |original, index|
          cuenta = CuentaContable.find_by(id: original.cuenta_contable_auxiliar_id, estado: true, is_control: false)
          raise ReglaIncompletaError, ['Falta una cuenta auxiliar histórica activa para revertir el asiento de la nota.'] unless cuenta
          control = CuentaContable.find_by(id: cuenta.cuenta_control_id, estado: true, is_control: true)
          raise ReglaIncompletaError, ['Falta una cuenta control histórica activa para revertir el asiento de la nota.'] unless control

          linea = {
            orden: index + 1,
            concepto: "Reversa #{original.rol_contable || 'nota'}",
            cuenta_contable_auxiliar_id: cuenta.id,
            cuenta_contable_control_id: control.id,
            valor_debito: original.valor_credito,
            valor_credito: original.valor_debito,
            cuenta_comun: original.cuenta_comun,
            rol_contable: original.rol_contable,
            tercero_type: original.tercero_type,
            tercero_id: original.tercero_id,
            entidad_type: original.entidad_type,
            entidad_id: original.entidad_id,
            origen_type: 'Nota',
            origen_id: nota.id,
            origen_detalle_type: original.origen_detalle_type,
            origen_detalle_id: original.origen_detalle_id
          }
          if (evidencia = original.evidencia_moneda_detalle_asiento)
            linea[:plantilla_linea_id] = evidencia.linea_plantilla_asiento_automatico_id
            linea[:evidencia_moneda] = {
              fuente_tasa: 'reversa', divisa_id: evidencia.divisa_id,
              es_moneda_funcional_snapshot: evidencia.es_moneda_funcional_snapshot,
              tasa_cambio_id: evidencia.tasa_cambio_id, divisa_codigo_snapshot: evidencia.divisa_codigo_snapshot,
              importe_divisa: evidencia.importe_divisa, tasa_aplicada: evidencia.tasa_aplicada,
              fecha_tasa: evidencia.fecha_tasa, ajuste_redondeo_funcional: evidencia.ajuste_redondeo_funcional
            }
          end
          linea
        end
        identidad = { evento_key: reversa_key, origen_type: 'Nota', origen_id: nota.id, revision: 1 }
        propuesta = identidad.merge(
          plantilla_key: evento_original.plantilla_key,
          plantilla_version: evento_original.plantilla_version,
          fecha: fecha_efectiva.to_date,
          total_debito: lineas.sum { |linea| BigDecimal((linea[:valor_debito] || 0).to_s) },
          total_credito: lineas.sum { |linea| BigDecimal((linea[:valor_credito] || 0).to_s) },
          lineas: lineas
        )
        propuesta[:idempotency_key] = IdentidadEvento.clave(**identidad)
        propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        asiento = Persistidor.new.procesar(
          propuesta: propuesta,
          usuario_creador_id: actor.id,
          comentario: "Reversa de nota de crédito ##{nota.id}: #{motivo}"[0, 255]
        )
        NotaCreditoVentaFx.new.revertir_partida!(nota, asiento, fecha_efectiva) if NotaCreditoVentaFx.aplica?(nota)
        SaldoFavorNotaVentaContado.new.registrar_reversa!(saldo, fecha_efectiva, actor, motivo) if saldo
        asiento
      rescue NotaCreditoVentaFx::Error, SaldoFavorNotaVentaContado::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
        raise ReglaIncompletaError, [error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message]
      rescue PeriodoFiscal::PeriodoCerradoError, ErrorPersistencia, ActiveRecord::RecordInvalid => error
        raise ReglaIncompletaError, [error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message]
      end

      # Las devoluciones físicas conservan su costo funcional histórico aunque
      # la parte comercial de la nota se exprese en otra moneda.
      def lineas_costo_fx!(nota:, plantilla:)
        validar_roles_costo_fx!(plantilla)
        construir_propuesta!(nota, plantilla, solo_costo: true).fetch(:lineas)
      end

      private

      def validar_roles_costo_fx!(plantilla)
        roles = plantilla.lineas_plantillas_asientos_automaticos.map(&:selector_key)
        unless %w[costo_ventas inventario].all? { |rol| roles.include?(rol) }
          raise ReglaIncompletaError, ['La plantilla debe incluir costo_ventas e inventario para la devolución física.']
        end
      end

      def validar_devoluciones_wac!(nota, asignaciones_faltantes: nil)
        detalles = nota.facturas_aplicadas.includes(detalles_facturas_notas: [:articulo, :detalle_factura])
          .flat_map(&:detalles_facturas_notas)
        detalles.each do |detalle|
          next unless detalle.cantidad_en_unidades.to_d.positive? && Inventario::MovimientoFisico.inventariable?(detalle.articulo)

          plan = asignaciones_faltantes&.[](detalle.id)
          filas_asignacion = AsignacionFaltanteNotaCredito.where(
            nota_id: nota.id, detalle_factura_nota_id: detalle.id, tipo: 'asignacion'
          ).order(:id).to_a
          if plan.present? || filas_asignacion.any?
            validar_asignaciones_faltantes_linea!(nota: nota, detalle: detalle,
              segmentos: plan || filas_asignacion)
            next
          end
          if Inventario::AsignadorFaltantesNotaCredito.requiere_asignacion?(detalle.detalle_factura)
            raise ReglaIncompletaError, ['La línea con faltante no tiene una distribución de devolución completa y verificable.']
          end

          if detalle_usa_asignaciones_despacho?(detalle)
            begin
              Inventario::DevolucionVentaValorizada.new.prevalidar_asignaciones_despacho!(nota: nota, detalle: detalle)
            rescue Inventario::DevolucionVentaValorizada::Error => error
              raise ReglaIncompletaError, [error.message]
            end
            next
          end

          if Inventario::DevolucionVentaValorizada.salida_wac_existente?(detalle: detalle)
            begin
              Inventario::DevolucionVentaValorizada.new.prevalidar!(nota: nota, detalle: detalle)
            rescue Inventario::DevolucionVentaValorizada::Error => error
              raise ReglaIncompletaError, [error.message]
            end
          elsif system_has_contabilidad == true || Inventario::DevolucionVentaValorizada.ledger_wac_existente?(articulo_id: detalle.articulo_id)
            raise ReglaIncompletaError, ['La factura origen no tiene una salida WAC verificable y el artículo ya requiere mantener conciliados sus ledgers; la devolución no se puede aceptar.']
          end
        end
        true
      end

      def validar_asignaciones_faltantes_linea!(nota:, detalle:, segmentos:)
        if segmentos.all? { |segmento| segmento.is_a?(AsignacionFaltanteNotaCredito) }
          rows = segmentos
          unless rows.all? { |row| row.estado == 'sellada' && row.tipo == 'asignacion' && row.valid? } &&
              rows.sum { |row| row.cantidad_base.to_d } == detalle.cantidad_en_unidades.to_d
            raise ReglaIncompletaError, ['La nota no conserva asignaciones selladas que cubran exactamente la cantidad de la línea.']
          end
          return true
        end

        unless nota.tipo_factura_id.to_i == TiposNotasId.credito.to_i && nota.serie.to_s != SerieFactura.electronica.to_s
          raise ReglaIncompletaError, ['La asignación de faltantes solo admite notas de crédito normales.']
        end
        raise ReglaIncompletaError, ['La asignación de faltantes no contiene segmentos válidos.'] unless segmentos.is_a?(Array) && segmentos.any?

        servicio = Inventario::AsignadorFaltantesNotaCredito.new
        segmentos.each do |tramo|
          faltante = tramo.fetch(:faltante)
          cantidad = tramo.fetch(:cantidad).to_d
          case tramo.fetch(:segmento)
          when 'pendiente_no_entregado'
            next
          when 'cubierto_wac'
            next unless faltante.contabilidad_habilitada_snapshot == true
            servicio.send(:cuenta_inventario_historica!, detalle)
            servicio.send(:cogs_cubierto!, detalle, faltante, cantidad)
            servicio.send(:dimensiones_contables_tramo, segmento: 'cubierto_wac', detalle: detalle,
              faltante: faltante, regularizacion: nil, contabilidad: true)
          when 'regularizado'
            regularizacion = tramo.fetch(:regularizacion)
            next unless faltante.contabilidad_habilitada_snapshot == true
            servicio.send(:snapshots_contables_regularizacion!, regularizacion)
            servicio.send(:importes_asignacion_regularizada!, regularizacion, cantidad)
          else
            raise ReglaIncompletaError, ['La nota contiene un segmento de faltante desconocido.']
          end
        end
        true
      rescue Inventario::AsignadorFaltantesNotaCredito::Error, KeyError => error
        raise ReglaIncompletaError, [error.message]
      end

      def nota_credito?(nota)
        [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i).include?(nota.tipo_factura_id.to_i)
      end

      def requiere_cogs_por_despacho?(nota)
        nota.facturas_aplicadas.includes(detalles_facturas_notas: { detalle_factura: :cabecera_factura })
          .flat_map(&:detalles_facturas_notas)
          .any? do |detalle|
            next false unless detalle.cantidad_en_unidades.to_d.positive? && Inventario::MovimientoFisico.inventariable?(detalle.articulo)
            next false unless detalle_usa_asignaciones_despacho?(detalle)

            asignaciones = AsignacionDespachoNotaCredito.where(detalle_factura_nota_id: detalle.id).includes(:detalle_conduce).to_a
            asignaciones.any? do |asignacion|
              dispatch = asignacion.detalle_conduce
              invoice_assignment = asignacion.asignacion_conduce_factura
              (invoice_assignment && %w[al_conducir al_facturar_diferido al_facturar_directo].include?(invoice_assignment.modo_cogs)) ||
                dispatch&.contabilidad_habilitada_snapshot == true || ContabilizacionAutomatica.exists?(
                evento_key: 'factura_venta_costo_ventas', origen_type: 'DetalleConduce',
                origen_id: dispatch&.id, revision: 1, estado: 'procesada'
              )
            end
          end
      end

      def validar_gate_al_facturar!(nota)
        return true if ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?

        allocations = AsignacionDespachoNotaCredito
          .joins(detalle_factura_nota: { factura_aplicada: :nota })
          .includes(:asignacion_conduce_factura, :detalle_conduce)
          .where(notas: { id: nota.id }).to_a
        al_facturar = allocations.any? do |allocation|
          allocation.detalle_conduce&.cogs_conduce_independiente_snapshot == 'al_facturar' ||
            %w[al_facturar_diferido al_facturar_directo].include?(allocation.modo_cogs) ||
            allocation.asignacion_conduce_factura&.modo_cogs&.start_with?('al_facturar')
        end
        raise ReglaIncompletaError, ['El posting/anulación de notas para conduces al_facturar permanece bloqueado hasta completar y habilitar el ciclo contable.'] if al_facturar

        true
      end

      def detalle_usa_asignaciones_despacho?(detalle)
        invoice_line = detalle.detalle_factura
        invoice = invoice_line&.cabecera_factura
        return false unless invoice_line && invoice
        return true if invoice.is_adelantada? && invoice.evento_salida_factura_adelantada == 'al_conducir'

        !invoice.is_adelantada? && AsignacionConduceFactura.exists?(detalle_factura_id: invoice_line.id)
      end

      def contexto!(nota)
        aplicaciones = nota.facturas_aplicadas.includes(:cabecera_factura, detalles_facturas_notas: [:articulo, :detalle_factura]).order(:id).to_a
        raise ReglaIncompletaError, ['La nota de crédito no tiene aplicaciones persistidas.'] if aplicaciones.empty?

        contado = SaldoFavorNotaVentaContado.aplica?(nota)
        SaldoFavorNotaVentaContado.new.validar!(nota) if contado

        aplicaciones.each do |aplicacion|
          factura = aplicacion.cabecera_factura
          cerrada_por_esta_nota = factura && !factura.estado && factura.tiene_nota && factura.balance.to_d.zero? &&
            nota.persisted? && nota.facturas_aplicadas.exists?(cabecera_factura_id: factura.id)
          raise ReglaIncompletaError, ['La factura origen de la nota no existe o está inactiva.'] unless factura&.persisted? && (factura.estado || cerrada_por_esta_nota)
          es_adelantada_al_conducir = factura.is_adelantada? && factura.evento_salida_factura_adelantada == 'al_conducir'
          raise ReglaIncompletaError, ['La factura no admite esta nota de crédito.'] unless
            factura.tipo.to_s.casecmp('venta').zero? && (contado || factura.condicion.to_s.casecmp('Crédito').zero?) && !factura.is_nota &&
              (!factura.is_adelantada? || es_adelantada_al_conducir) && factura.pre_factura.blank?
          if factura.detalle_recibos.exists? && !NotaCreditoVentaFx.aplica?(nota)
            raise ReglaIncompletaError, ['La factura ya tiene cobros aplicados. La nota no revierte recibos ni caja/banco; configure primero un flujo seguro para saldos cobrados.']
          end

          evento = ContabilizacionAutomatica.find_by(
            evento_key: contado ? 'factura_venta_contado' : EVENTO_FACTURA_CREDITO,
            origen_type: 'CabeceraFactura',
            origen_id: factura.id,
            revision: 1,
            estado: 'procesada'
          )
          asiento = evento&.cabeza_asiento_contable
          raise ReglaIncompletaError, ["La factura ##{factura.id} no tiene un asiento de venta a crédito procesado con roles históricos; no se puede contabilizar su nota."] unless asiento&.persisted?
        end

        aplicaciones
      end

      def plantilla_vigente!(nota)
        fecha = nota.fecha_equivalente&.to_date
        raise ReglaIncompletaError, ['La nota de crédito no tiene una fecha efectiva válida.'] unless fecha

        contado = SaldoFavorNotaVentaContado.aplica?(nota)
        evento = contado ? EVENTO_CONTADO : EVENTO_KEY
        plantillas = PlantillaAsientoAutomatico.vigente(evento, fecha).limit(2).to_a
        raise ReglaIncompletaError, ['No hay una plantilla publicada y vigente para notas de crédito de ventas. Configure y publique nota_credito_venta antes de registrar la nota.'] if plantillas.empty?
        raise ReglaIncompletaError, ['Hay más de una plantilla publicada y vigente para notas de crédito de ventas.'] if plantillas.length > 1

        plantilla = plantillas.first
        plantilla.validar_completa!
        return plantilla if contado
        lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a
        unless lineas.all? { |linea| linea.ambito == 'detalle' && linea.selector_tipo == 'cuenta_origen' && ROLES.include?(linea.selector_key) && linea.importe_key == 'valor_funcional' && linea.lado == LADOS_NOTA[linea.selector_key] }
          raise ReglaIncompletaError, ['La plantilla nota_credito_venta debe usar roles históricos, ámbito detalle, valor_funcional y el lado inverso establecido para cada rol.']
        end
        raise ReglaIncompletaError, ['La plantilla debe incluir exactamente una línea para ingreso_ventas y cuenta_por_cobrar.'] unless
          lineas.count { |linea| linea.selector_key == 'ingreso_ventas' } == 1 && lineas.count { |linea| linea.selector_key == 'cuenta_por_cobrar' } == 1
        raise ReglaIncompletaError, ['La plantilla solo puede incluir una línea por cada rol histórico.'] unless lineas.map(&:selector_key).uniq.length == lineas.length
        roles_costo = lineas.count { |linea| %w[costo_ventas inventario].include?(linea.selector_key) }
        raise ReglaIncompletaError, ['La plantilla debe configurar juntos los roles costo_ventas e inventario para devoluciones físicas.'] unless [0, 2].include?(roles_costo)

        plantilla
      end

      def validar_ajuste_precio!(detalle_nota:, detalle_origen:, asiento_origen:, creditos_previos:, puede_acreditar_itbis:)
        total = decimal!(detalle_nota.total, 'total del ajuste de precio')
        raise ReglaIncompletaError, ['El ajuste de precio debe tener un importe positivo.'] unless total.positive?
        itbis = importe_detalle_nota!(detalle_nota, :itbis_real)
        descuento = importe_detalle_nota!(detalle_nota, :descuento_real)
        raise ReglaIncompletaError, ['La nota se emitió fuera del plazo para acreditar ITBIS; el ajuste debe excluir el impuesto.'] if !puede_acreditar_itbis && itbis.positive?
        base = total - itbis
        raise ReglaIncompletaError, ['El ITBIS del ajuste supera el total acreditado.'] if base.negative?

        total_previo = creditos_previos.sum { |detalle| decimal!(detalle.total, 'total de crédito previo') }
        itbis_previo = creditos_previos.sum { |detalle| importe_detalle_nota!(detalle, :itbis_real) }
        base_previa = creditos_previos.sum { |detalle| decimal!(detalle.total, 'total de crédito previo') - importe_detalle_nota!(detalle, :itbis_real) }
        descuento_previo = creditos_previos.sum { |detalle| importe_detalle_nota!(detalle, :descuento_real) }
        total_historico = decimal!(detalle_origen.total, 'total histórico')
        itbis_historico = decimal!(detalle_origen.itbis || 0, 'ITBIS histórico')
        base_historica = base_historica!(detalle_origen)
        descuento_historico = decimal!(detalle_origen.descuento_valor || 0, 'descuento histórico')
        raise ReglaIncompletaError, ['El ajuste de precio supera el importe histórico de la línea de factura.'] if total_previo + total > total_historico
        raise ReglaIncompletaError, ['El ajuste de precio supera el importe histórico de base disponible de la línea de factura.'] if base_previa + base > base_historica
        raise ReglaIncompletaError, ['El ITBIS del ajuste supera el ITBIS histórico disponible de la línea de factura.'] if itbis_previo + itbis > itbis_historico
        raise ReglaIncompletaError, ['El descuento del ajuste supera el descuento histórico disponible de la línea de factura.'] if descuento_previo + descuento > descuento_historico

        ingreso = asiento_origen.detalles_asientos_contables.where(
          rol_contable: 'ingreso_ventas', origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_origen.id
        ).to_a
        raise ReglaIncompletaError, ['La factura original no tiene una línea única de ingreso para determinar el ajuste de precio.'] unless ingreso.one? && ingreso.first.valor_credito.present?
        importe_ingreso = importe_ingreso_ajuste!(asiento_origen, total, itbis, descuento)
        ingreso_previo = importe_notas_previas(creditos_previos, 'ingreso_ventas', :valor_debito)
        disponible_ingreso = decimal!(ingreso.first.valor_credito, 'ingreso histórico') - ingreso_previo
        raise ReglaIncompletaError, ['El ajuste de precio supera el importe de ingreso histórico disponible para la línea.'] if importe_ingreso > disponible_ingreso

        validar_ajuste_rol_historico!(asiento_origen, creditos_previos, 'descuento_ventas', :valor_debito, :valor_credito, descuento, detalle_origen_id: detalle_origen.id) if descuento.positive?
        validar_ajuste_rol_historico!(asiento_origen, creditos_previos, 'itbis_ventas', :valor_credito, :valor_debito, itbis) if itbis.positive?

        [total, itbis, descuento]
      end

      def importe_key_historico_venta!(asiento, rol)
        evento = ContabilizacionAutomatica.find_by(cabeza_asiento_contable_id: asiento.id, estado: 'procesada')
        raise ReglaIncompletaError, ['No se encontró la versión histórica de la plantilla de venta.'] unless evento

        plantilla = PlantillaAsientoAutomatico.find_by(key: evento.plantilla_key, version: evento.plantilla_version)
        lineas = plantilla&.lineas_plantillas_asientos_automaticos&.to_a&.select { |linea| linea.rol_contable_semantico(evento.evento_key) == rol } || []
        raise ReglaIncompletaError, ["No se pudo identificar una fuente única de importe histórico para el rol #{rol}."] unless lineas.one?

        lineas.first.importe_key
      end

      def importe_ingreso_ajuste!(asiento, total, itbis, descuento)
        ingreso_key = importe_key_historico_venta!(asiento, 'ingreso_ventas')
        case ingreso_key
        when 'base_bruta' then total - itbis + descuento
        when 'base_neta' then total - itbis
        when 'total' then total - itbis
        else
          raise ReglaIncompletaError, ["El ajuste de precio no admite la fuente histórica #{ingreso_key} para ingresos de venta."]
        end
      end

      def validar_ajuste_rol_historico!(asiento_origen, creditos_previos, rol, lado_original, lado_nota, monto, detalle_origen_id: nil)
        historicas_query = asiento_origen.detalles_asientos_contables.where(rol_contable: rol)
        historicas_query = historicas_query.where(origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_origen_id) if detalle_origen_id
        historicas = historicas_query.to_a
        return true if historicas.empty?
        raise ReglaIncompletaError, ["La factura original no conserva la cuenta histórica del rol #{rol} requerido por el ajuste."] unless historicas.one? && historicas.first.public_send(lado_original).present?

        original = decimal!(historicas.first.public_send(lado_original), "importe histórico #{rol}")
        previo = importe_notas_previas(creditos_previos, rol, lado_nota)
        raise ReglaIncompletaError, ["El ajuste supera el importe histórico disponible del rol #{rol}."] if previo + monto > original
      end

      def importe_notas_previas(detalles, rol, lado)
        ids = detalles.map(&:id)
        return BigDecimal('0') if ids.empty?

        DetalleAsientoContable.where(
          rol_contable: rol,
          origen_detalle_type: 'DetalleFacturaNota',
          origen_detalle_id: ids
        ).to_a.sum { |detalle| decimal!(detalle.public_send(lado) || 0, "importe previo #{rol}") }
      end

      # Los campos *_real almacenan el importe total acreditado por la línea.
      # En devoluciones físicas el frontend conserva `descuento_real=0` como
      # placeholder y envía el descuento proporcional en `descuento`; en ajustes
      # de precio, en cambio, cero es un delta válido y debe respetarse.
      def importe_detalle_nota!(detalle, campo)
        valor = case campo
        when :itbis_real
          detalle.itbis_real.nil? ? detalle.itbis : detalle.itbis_real
        when :descuento_real
          cantidad = decimal!(detalle.cantidad_en_unidades || 0, 'cantidad de la línea de nota')
          real = detalle.descuento_real
          if cantidad.positive? && decimal!(real || 0, 'descuento real de la línea de nota').zero? && !detalle.descuento.nil?
            detalle.descuento
          elsif real.nil?
            detalle.descuento
          else
            real
          end
        when :total
          detalle.total
        else
          raise ReglaIncompletaError, ["No se reconoce el importe #{campo} de la línea de nota."]
        end
        decimal!(valor || 0, campo == :itbis_real ? 'ITBIS de la línea de nota' : campo == :descuento_real ? 'descuento de la línea de nota' : 'total de la línea de nota')
      end

      def base_historica!(detalle_origen)
        total = decimal!(detalle_origen.total, 'total histórico de la línea')
        itbis = decimal!(detalle_origen.itbis || 0, 'ITBIS histórico de la línea')
        raise ReglaIncompletaError, ['El ITBIS histórico supera el total de la línea de factura.'] if itbis > total

        total - itbis
      end

      def puede_acreditar_itbis?(nota, factura)
        fecha_nota = nota.created_at&.in_time_zone&.to_date
        fecha_factura = factura.fecha_equivalente&.in_time_zone&.to_date
        raise ReglaIncompletaError, ['No se puede determinar el plazo fiscal: la nota o la factura no conserva una fecha válida.'] unless fecha_nota && fecha_factura
        raise ReglaIncompletaError, ['La fecha de emisión de la factura es posterior a la creación de la nota.'] if fecha_factura > fecha_nota
        raise ReglaIncompletaError, ['La fecha de creación de la nota está en el futuro; requiere revisión.'] if fecha_nota > Date.current

        (fecha_nota - fecha_factura).to_i < 30
      rescue ArgumentError, TypeError
        raise ReglaIncompletaError, ['No se puede determinar el plazo fiscal por fechas ambiguas o inválidas.']
      end

      def validar_limite_monetario!(creditos_previos, campo, historico, importe_actual, etiqueta)
        monto_historico = decimal!(historico || 0, "#{etiqueta} histórico")
        monto_previo = creditos_previos.sum do |detalle|
          importe_detalle_nota!(detalle, campo)
        end
        raise ReglaIncompletaError, ["El crédito acumulado supera el importe histórico disponible de #{etiqueta}."] if monto_previo + importe_actual > monto_historico
      end

      def validar_detalles!(nota, plantilla: nil, asignaciones_faltantes: nil)
        aplicaciones = nota.facturas_aplicadas.includes(:cabecera_factura, detalles_facturas_notas: [:articulo, :detalle_factura]).order(:id).to_a
        ids_detalles = aplicaciones.flat_map(&:detalles_facturas_notas).map(&:detalle_factura_id).uniq
        ids_nota = aplicaciones.flat_map(&:detalles_facturas_notas).map(&:detalle_factura_id)
        raise ReglaIncompletaError, ['Cada línea de factura solo puede aparecer una vez por nota; combine las cantidades e importes del mismo detalle.'] unless ids_nota.uniq.length == ids_nota.length
        creditos_previos = DetalleFacturaNota.joins(factura_aplicada: :nota)
          .where(detalle_factura_id: ids_detalles, notas: { estado: true, tipo_factura_id: [TiposNotasId.credito, TiposNotasId.credito_electronica].compact })
          .where.not(notas: { id: nota.id }).includes(factura_aplicada: :nota).to_a

        creditos_previos.each do |detalle|
          previo = detalle.factura_aplicada.nota
          evento = ContabilizacionAutomatica.find_by(evento_key: [EVENTO_KEY, EVENTO_CONTADO], origen_type: 'Nota', origen_id: previo.id, revision: 1, estado: 'procesada')
          raise ReglaIncompletaError, ['Existe una nota de crédito activa anterior sin asiento automático verificable para el mismo detalle de factura; requiere revisión antes de contabilizar otra.'] unless evento&.cabeza_asiento_contable_id.present?
        end
        unidades_previas = creditos_previos.group_by(&:detalle_factura_id).transform_values do |detalles|
          detalles.sum { |detalle| decimal!(detalle.cantidad_en_unidades, 'cantidad devuelta anterior') }
        end
        creditos_previos_por_detalle = creditos_previos.group_by(&:detalle_factura_id)
        itbis_total_esperado = BigDecimal('0')
        total_nota_esperado = BigDecimal('0')

        aplicaciones.each do |aplicacion|
          factura = aplicacion.cabecera_factura
          puede_acreditar_itbis = puede_acreditar_itbis?(nota, factura)
          contado = SaldoFavorNotaVentaContado.aplica?(nota)
          evento = ContabilizacionAutomatica.find_by(evento_key: contado ? 'factura_venta_contado' : EVENTO_FACTURA_CREDITO, origen_type: 'CabeceraFactura', origen_id: factura.id, revision: 1, estado: 'procesada')
          asiento = evento&.cabeza_asiento_contable
          cxc = asiento&.detalles_asientos_contables&.where(rol_contable: 'cuenta_por_cobrar')&.to_a || []
          raise ReglaIncompletaError, ["La factura ##{factura.id} no conserva una única CxC histórica identificable."] unless contado || (cxc.one? && cxc.first.valor_debito.present?)
          aplicacion.detalles_facturas_notas.each do |detalle_nota|
            detalle_origen = detalle_nota.detalle_factura
            raise ReglaIncompletaError, ['La nota contiene un detalle sin vínculo a su línea de factura original.'] unless detalle_origen&.persisted? && detalle_origen.cabecera_factura_id == factura.id
            cantidad_vendida = decimal!(detalle_origen.cantidad_en_unidades, 'cantidad facturada')
            cantidad_credito = decimal!(detalle_nota.cantidad_en_unidades, 'cantidad devuelta')
            raise ReglaIncompletaError, ['La línea origen debe conservar una cantidad histórica positiva.'] unless cantidad_vendida.positive?
            if cantidad_credito.positive? && Inventario::MovimientoFisico.inventariable?(detalle_nota.articulo)
              plan_faltantes = asignaciones_faltantes&.[](detalle_nota.id)
              filas_faltantes = AsignacionFaltanteNotaCredito.where(nota_id: nota.id,
                detalle_factura_nota_id: detalle_nota.id, tipo: 'asignacion').order(:id).to_a
              asignacion_faltantes = plan_faltantes.present? || filas_faltantes.any?
              if asignacion_faltantes
                segmentos = plan_faltantes || filas_faltantes
                requiere_posting_cogs = if segmentos.first.is_a?(AsignacionFaltanteNotaCredito)
                  segmentos.any? { |row| row.segmento != 'pendiente_no_entregado' && row.contabilidad_habilitada_snapshot == true }
                else
                  segmentos.any? do |row|
                    row[:segmento] != 'pendiente_no_entregado' && row[:faltante]&.contabilidad_habilitada_snapshot == true
                  end
                end
                if requiere_posting_cogs
                  roles_configurados = (plantilla || plantilla_vigente!(nota)).lineas_plantillas_asientos_automaticos.map(&:selector_key)
                  unless roles_configurados.include?('costo_ventas') && roles_configurados.include?('inventario')
                    raise ReglaIncompletaError, ['La plantilla debe incluir los roles históricos costo_ventas e inventario para los segmentos entregados con snapshot contable.']
                  end
                end
                validar_asignaciones_faltantes_linea!(nota: nota, detalle: detalle_nota, segmentos: segmentos)
              elsif Inventario::AsignadorFaltantesNotaCredito.requiere_asignacion?(detalle_origen)
                raise ReglaIncompletaError, ['La línea con faltante no tiene asignaciones completas para contabilizar su nota.']
              elsif detalle_usa_asignaciones_despacho?(detalle_nota)
                roles_configurados = (plantilla || plantilla_vigente!(nota)).lineas_plantillas_asientos_automaticos.map(&:selector_key)
                unless roles_configurados.include?('costo_ventas') && roles_configurados.include?('inventario')
                  raise ReglaIncompletaError, ['La plantilla debe incluir los roles históricos costo_ventas e inventario para contabilizar devoluciones físicas.']
                end
                begin
                  Inventario::DevolucionVentaValorizada.new.prevalidar_asignaciones_despacho!(nota: nota, detalle: detalle_nota)
                rescue Inventario::DevolucionVentaValorizada::Error => error
                  raise ReglaIncompletaError, [error.message]
                end
              else
                roles_configurados = (plantilla || plantilla_vigente!(nota)).lineas_plantillas_asientos_automaticos.map(&:selector_key)
                unless roles_configurados.include?('costo_ventas') && roles_configurados.include?('inventario')
                  raise ReglaIncompletaError, ['La plantilla debe incluir los roles históricos costo_ventas e inventario para contabilizar devoluciones físicas.']
                end
                cogs_event = ContabilizacionAutomatica.find_by(
                  evento_key: 'factura_venta_costo_ventas', origen_type: 'CabeceraFactura',
                  origen_id: factura.id, revision: 1, estado: 'procesada'
                )
                cogs_asiento = cogs_event&.cabeza_asiento_contable
                raise ReglaIncompletaError, ['La factura origen no tiene asiento COGS histórico; no se puede contabilizar la devolución.'] unless cogs_asiento&.persisted?
                %w[costo_ventas inventario].each do |rol_cogs|
                  cogs_lines = cogs_asiento.detalles_asientos_contables.where(
                    rol_contable: rol_cogs, origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_origen.id
                  ).to_a
                  lado_original = rol_cogs == 'costo_ventas' ? :valor_debito : :valor_credito
                  unless cogs_lines.one? && cogs_lines.first.public_send(lado_original).present? && cogs_lines.first.cuenta_contable_auxiliar_id.present?
                    raise ReglaIncompletaError, ["La factura original no conserva una cuenta histórica única para el rol #{rol_cogs} de la línea devuelta."]
                  end
                end
              end
            end

            if cantidad_credito.zero?
              total_linea_esperado, itbis_esperado, descuento_esperado = validar_ajuste_precio!(
                detalle_nota: detalle_nota,
                detalle_origen: detalle_origen,
                asiento_origen: asiento,
                creditos_previos: creditos_previos_por_detalle.fetch(detalle_origen.id, []),
                puede_acreditar_itbis: puede_acreditar_itbis
              )
            else
              unidades_total = unidades_previas.fetch(detalle_origen.id, BigDecimal('0')) + cantidad_credito
              raise ReglaIncompletaError, ['La cantidad de la nota supera la cantidad facturada disponible.'] if unidades_total > cantidad_vendida
              cantidad_previa = unidades_previas.fetch(detalle_origen.id, BigDecimal('0'))
              base_previa = cantidad_previa / cantidad_vendida
              base_actual = unidades_total / cantidad_vendida
              base_historica = base_historica!(detalle_origen)
              base_linea_esperada = distribuir(base_historica, base_actual) - distribuir(base_historica, base_previa)
              itbis_historico = decimal!(detalle_origen.itbis || 0, 'ITBIS histórico')
              itbis_esperado = if puede_acreditar_itbis
                distribuir(itbis_historico, base_actual) - distribuir(itbis_historico, base_previa)
              else
                BigDecimal('0')
              end
              total_linea_esperado = base_linea_esperada + itbis_esperado
              descuento_historico = decimal!(detalle_origen.descuento_valor || 0, 'descuento histórico')
              descuento_esperado = distribuir(descuento_historico, base_actual) - distribuir(descuento_historico, base_previa)
              validar_importe_nota!(detalle_nota.total, total_linea_esperado, 'El total del detalle de nota no coincide con el valor histórico disponible de la factura.')
              itbis_linea = importe_detalle_nota!(detalle_nota, :itbis_real)
              validar_importe_nota!(itbis_linea, itbis_esperado, 'El ITBIS total del detalle de nota no coincide con el valor histórico disponible de la factura.')
              descuento_linea = importe_detalle_nota!(detalle_nota, :descuento_real)
              validar_importe_nota!(descuento_linea, descuento_esperado, 'El descuento del detalle de nota no coincide con el valor histórico disponible de la factura.')
              itbis_esperado = itbis_linea
              descuento_esperado = descuento_linea
            end
            itbis_total_esperado += itbis_esperado
            total_nota_esperado += total_linea_esperado
            ingreso = asiento.detalles_asientos_contables.where(rol_contable: 'ingreso_ventas', origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_origen.id).to_a
            raise ReglaIncompletaError, ['La factura original no tiene una línea única de ingreso de ventas para el detalle devuelto.'] unless ingreso.one? && ingreso.first.valor_credito.present?
            descuento = asiento.detalles_asientos_contables.where(rol_contable: 'descuento_ventas', origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_origen.id).to_a
            if descuento.length > 1
              raise ReglaIncompletaError, ['La factura original tiene roles históricos de descuento ambiguos para el detalle devuelto.']
            end
            tax = asiento.detalles_asientos_contables.where(rol_contable: 'itbis_ventas').to_a
            if decimal!(detalle_origen.itbis || 0, 'ITBIS histórico').positive? &&
               !(tax.one? && tax.first.valor_credito.present? && decimal!(tax.first.valor_credito, 'ITBIS contable histórico').positive? && tax.first.cuenta_contable_auxiliar_id.present?)
              raise ReglaIncompletaError, ['La factura original tiene ITBIS, pero no conserva exactamente una cuenta histórica de ITBIS de ventas identificable.']
            end
            if tax.any? && !(tax.one? && tax.first.valor_credito.present? && tax.first.cuenta_contable_auxiliar_id.present?)
              raise ReglaIncompletaError, ['La factura original no conserva una única cuenta histórica de ITBIS de ventas.']
            end

            previos = creditos_previos_por_detalle.fetch(detalle_origen.id, [])
            base_previa_monetaria = previos.sum { |detalle| decimal!(detalle.total, 'total de crédito previo') - importe_detalle_nota!(detalle, :itbis_real) }
            base_actual_monetaria = total_linea_esperado - itbis_esperado
            raise ReglaIncompletaError, ['El crédito acumulado supera el importe histórico disponible de base de la línea.'] if base_previa_monetaria + base_actual_monetaria > base_historica!(detalle_origen)
            validar_limite_monetario!(previos, :total, detalle_origen.total, total_linea_esperado, 'total')
            validar_limite_monetario!(previos, :itbis_real, detalle_origen.itbis, itbis_esperado, 'ITBIS')
            validar_limite_monetario!(previos, :descuento_real, detalle_origen.descuento_valor, descuento_esperado, 'descuento')

            ingreso_historico = decimal!(ingreso.first.valor_credito, 'ingreso histórico')
            ingreso_actual = if cantidad_credito.zero?
              importe_ingreso_ajuste!(asiento, total_linea_esperado, itbis_esperado, descuento_esperado)
            else
              cantidad_previa = unidades_previas.fetch(detalle_origen.id, BigDecimal('0'))
              base_previa = cantidad_previa / cantidad_vendida
              base_actual = (cantidad_previa + cantidad_credito) / cantidad_vendida
              distribuir(ingreso_historico, base_actual) - distribuir(ingreso_historico, base_previa)
            end
            ingreso_previo = importe_notas_previas(previos, 'ingreso_ventas', :valor_debito)
            raise ReglaIncompletaError, ['El crédito acumulado supera el importe histórico de ingreso disponible para el detalle.'] if ingreso_previo + ingreso_actual > ingreso_historico

            if descuento.one?
              monto_descuento_original = decimal!(descuento.first.valor_debito, 'descuento contable histórico')
              descuento_previo_contable = importe_notas_previas(previos, 'descuento_ventas', :valor_credito)
              raise ReglaIncompletaError, ['El crédito acumulado supera el importe histórico de descuento disponible para el detalle.'] if descuento_previo_contable + descuento_esperado > monto_descuento_original
            end
          end
        end
        validar_importe_nota!(nota.total, total_nota_esperado, 'El total de la nota no coincide con los importes históricos devueltos.')
        validar_importe_nota!(nota.itbis, itbis_total_esperado, 'El ITBIS de cabecera de la nota no coincide con la suma de importes históricos devueltos.') if nota.itbis.present? || itbis_total_esperado.positive?
        true
      end

      def construir_propuesta!(nota, plantilla, solo_costo: false)
        aplicaciones = contexto!(nota)
        contado = SaldoFavorNotaVentaContado.aplica?(nota)
        validar_detalles!(nota, plantilla: plantilla) unless solo_costo
        lineas_plantilla = plantilla.lineas_plantillas_asientos_automaticos.to_a
        lineas_plantilla = lineas_plantilla.reject { |l| l.selector_key == 'saldo_favor_cliente' } if contado
        lineas_plantilla = lineas_plantilla.select { |l| %w[costo_ventas inventario].include?(l.selector_key) } if solo_costo
        lineas = []
        aplicaciones.each do |aplicacion|
          factura = aplicacion.cabecera_factura
          evento = ContabilizacionAutomatica.find_by!(evento_key: contado ? 'factura_venta_contado' : EVENTO_FACTURA_CREDITO, origen_type: 'CabeceraFactura', origen_id: factura.id, revision: 1, estado: 'procesada')
          asiento_origen = evento.cabeza_asiento_contable
          evento_cogs = ContabilizacionAutomatica.find_by(
            evento_key: 'factura_venta_costo_ventas', origen_type: 'CabeceraFactura', origen_id: factura.id,
            revision: 1, estado: 'procesada'
          )
          asiento_cogs = evento_cogs&.cabeza_asiento_contable
          aplicacion.detalles_facturas_notas.each do |detalle_nota|
            next if solo_costo && (detalle_nota.cantidad_en_unidades.to_d.zero? || !Inventario::MovimientoFisico.inventariable?(detalle_nota.articulo))

            fuente = detalle_nota.detalle_factura
            cantidad_vendida = decimal!(fuente.cantidad_en_unidades, 'cantidad facturada')
            cantidad_actual = decimal!(detalle_nota.cantidad_en_unidades, 'cantidad devuelta')
            cantidades_previas = DetalleFacturaNota.joins(factura_aplicada: :nota)
              .where(detalle_factura_id: fuente.id, notas: { estado: true, tipo_factura_id: [TiposNotasId.credito, TiposNotasId.credito_electronica].compact })
              .where.not(notas: { id: nota.id }).sum(:cantidad_en_unidades).to_d
            cantidades_previas += cantidad_actual
            proporcion = cantidades_previas / cantidad_vendida
            anterior = (cantidades_previas - cantidad_actual) / cantidad_vendida
            ajuste = cantidad_actual.zero?
            ajuste_total = decimal!(detalle_nota.total, 'total del ajuste')
            ajuste_itbis = importe_detalle_nota!(detalle_nota, :itbis_real)
            ajuste_descuento = importe_detalle_nota!(detalle_nota, :descuento_real)
            importe_ingreso_ajuste = if ajuste
              importe_ingreso_ajuste!(asiento_origen, ajuste_total, ajuste_itbis, ajuste_descuento)
            end

            lineas_plantilla.each do |linea_plantilla|
              rol = linea_plantilla.selector_key
              if %w[costo_ventas inventario].include?(rol)
                next if cantidad_actual.zero?
                next unless Inventario::MovimientoFisico.inventariable?(detalle_nota.articulo)
                factura_origen = fuente.cabecera_factura
                asignaciones_faltante = AsignacionFaltanteNotaCredito.where(
                  nota_id: nota.id, detalle_factura_nota_id: detalle_nota.id, tipo: 'asignacion'
                ).order(:id).to_a
                if asignaciones_faltante.any?
                  unless asignaciones_faltante.all? { |row| row.estado == 'sellada' && row.valid? } &&
                      asignaciones_faltante.sum { |row| row.cantidad_base.to_d } == cantidad_actual
                    raise ReglaIncompletaError, ['Las asignaciones de faltantes deben estar selladas y cubrir exactamente la cantidad devuelta antes del posting.']
                  end

                  asignaciones_faltante.each do |asignacion|
                    next if asignacion.segmento == 'pendiente_no_entregado' || !asignacion.contabilidad_habilitada_snapshot

                    monto_faltante = decimal!(asignacion.valor_funcional_cogs_snapshot,
                      'COGS histórico congelado de la asignación de faltante')
                    raise ReglaIncompletaError, ['La asignación no conserva un importe COGS positivo exacto a seis decimales.'] unless
                      monto_faltante.positive? && monto_faltante == monto_faltante.round(6, BigDecimal::ROUND_HALF_UP)
                    cuenta_id = rol == 'costo_ventas' ? asignacion.cuenta_contable_costo_ventas_id :
                      asignacion.cuenta_contable_inventario_id
                    cuenta = CuentaContable.find_by(id: cuenta_id, estado: true, is_control: false)
                    grupo_esperado = rol == 'costo_ventas' ? 5 : 1
                    unless cuenta&.grupo_cuenta&.grupo == grupo_esperado
                      raise ReglaIncompletaError, ["La cuenta histórica de #{rol} de la asignación ya no está activa o no pertenece al grupo permitido."]
                    end
                    control = CuentaContable.find_by(id: cuenta.cuenta_control_id, estado: true, is_control: true)
                    raise ReglaIncompletaError, ["La cuenta histórica de #{rol} no conserva una cuenta control activa."] unless control
                    cuenta_comun = rol == 'costo_ventas' ? asignacion.cuenta_comun_cogs_snapshot :
                      asignacion.cuenta_comun_inventario_snapshot
                    entidad_type = rol == 'costo_ventas' ? asignacion.entidad_type_cogs_snapshot :
                      asignacion.entidad_type_inventario_snapshot
                    entidad_id = rol == 'costo_ventas' ? asignacion.entidad_id_cogs_snapshot :
                      asignacion.entidad_id_inventario_snapshot
                    unless [true, false].include?(cuenta_comun) &&
                        ((entidad_type.nil? && entidad_id.nil?) || (entidad_type.present? && entidad_id.present?))
                      raise ReglaIncompletaError, ['La asignación no conserva las dimensiones históricas de cuenta común/entidad.']
                    end
                    lineas << {
                      orden: lineas.length + 1,
                      cuenta_contable_auxiliar_id: cuenta.id,
                      cuenta_contable_control_id: control.id,
                      valor_debito: linea_plantilla.lado == 'debito' ? monto_faltante : nil,
                      valor_credito: linea_plantilla.lado == 'credito' ? monto_faltante : nil,
                      cuenta_comun: cuenta_comun == true,
                      rol_contable: rol,
                      tercero_type: nota.cliente&.class&.base_class&.name,
                      tercero_id: nota.cliente_id,
                      origen_type: 'Nota',
                      origen_id: nota.id,
                      origen_detalle_type: 'AsignacionFaltanteNotaCredito',
                      origen_detalle_id: asignacion.id,
                      entidad_type: entidad_type,
                      entidad_id: entidad_id
                    }
                  end
                  next
                elsif detalle_usa_asignaciones_despacho?(detalle_nota)
                  asignaciones = AsignacionDespachoNotaCredito.where(detalle_factura_nota_id: detalle_nota.id)
                    .includes(:detalle_conduce).order(:detalle_conduce_id).to_a
                  raise ReglaIncompletaError, ['La devolución no conserva asignaciones de despacho persistidas.'] if asignaciones.empty?

                  asignaciones.each do |asignacion|
                    despacho = asignacion.detalle_conduce
                    unless asignacion.snapshot_contable_capturado?
                      raise ReglaIncompletaError, ['La asignación de devolución no conserva un snapshot de costo capturado; los registros legacy o pendientes requieren revisión.']
                    end
                    salidas_despacho = MovimientoInventarioValorizado.where(
                      origen_type: 'CabeceraConduce', origen_id: despacho.cabecera_conduce_id,
                      origen_detalle_type: 'DetalleConduce', origen_detalle_id: despacho.id,
                      articulo_id: detalle_nota.articulo_id, tipo: 'venta', direccion: 'salida', reversa_de_id: nil
                    ).to_a
                    raise ReglaIncompletaError, ['El despacho asignado no conserva una salida WAC única.'] unless salidas_despacho.one?
                    movimiento_wac = MovimientoInventarioValorizado.where(
                      origen_type: 'Nota', origen_id: nota.id,
                      origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: detalle_nota.id,
                      tipo: 'devolucion_venta', direccion: 'entrada',
                      movimiento_venta_origen_id: salidas_despacho.first.id,
                      reversa_de_id: nil
                    ).to_a
                    raise ReglaIncompletaError, ['Cada asignación debe tener exactamente un movimiento WAC de devolución ligado a su despacho origen.'] unless
                      movimiento_wac.one? && movimiento_wac.first.cantidad_base.to_d == asignacion.cantidad_base.to_d

                    unless asignacion.valor_wac_devuelto.to_d.positive? &&
                        asignacion.valor_wac_devuelto.to_d == movimiento_wac.first.valor_funcional.to_d
                      raise ReglaIncompletaError, ['El costo WAC de la asignación no coincide con su movimiento de devolución.']
                    end
                    if asignacion.modo_cogs == 'sin_contabilidad'
                      unless asignacion.valor_funcional_cogs_devuelto.to_d.zero? &&
                          asignacion.cuenta_contable_contrapartida_id.nil? && asignacion.cuenta_contable_costo_ventas_id.nil?
                        raise ReglaIncompletaError, ['La asignación sin_contabilidad tiene datos GL incompatibles.']
                      end
                      next
                    end
                    unless %w[al_conducir al_facturar_diferido al_facturar_directo].include?(asignacion.modo_cogs) &&
                        asignacion.valor_funcional_cogs_devuelto.to_d.positive? &&
                        asignacion.cuenta_contable_contrapartida_id.present? && asignacion.cuenta_contable_costo_ventas_id.present?
                      raise ReglaIncompletaError, ['El modo COGS de la asignación no está soportado o su snapshot es incompleto.']
                    end
                    monto_despacho = decimal!(asignacion.valor_funcional_cogs_devuelto, 'costo GL valorizado devuelto')
                    unless monto_despacho.positive? && monto_despacho == monto_despacho.round(6, BigDecimal::ROUND_HALF_UP) &&
                        asignacion.valor_funcional_cogs_devuelto.to_d == monto_despacho
                      raise ReglaIncompletaError, ['El costo GL de la asignación debe ser positivo, exacto a seis decimales e inmutable.']
                    end

                    if asignacion.asignacion_conduce_factura_id.present?
                      begin
                        source_snapshot = AsignacionDespachoNotaCredito.validar_snapshot_factura!(
                          dispatch: despacho, asignacion_factura: asignacion.asignacion_conduce_factura
                        )
                      rescue AsignacionDespachoNotaCredito::Error => error
                        raise ReglaIncompletaError, [error.message]
                      end
                      source_line = source_snapshot.fetch(:lineas_historicas).fetch(rol.to_sym)
                      account_snapshot_id = rol == 'costo_ventas' ? asignacion.cuenta_contable_costo_ventas_id :
                        asignacion.cuenta_contable_contrapartida_id
                      raise ReglaIncompletaError, ["La cuenta histórica de #{rol} difiere del snapshot de la nota."] unless
                        source_line.cuenta_contable_auxiliar_id.to_s == account_snapshot_id.to_s
                    else
                      evento_despacho = ContabilizacionAutomatica.find_by(
                        evento_key: 'factura_venta_costo_ventas', origen_type: 'DetalleConduce',
                        origen_id: despacho.id, revision: 1, estado: 'procesada'
                      )
                      asiento_despacho = evento_despacho&.cabeza_asiento_contable
                      unless evento_despacho&.procesada_historicamente? && asiento_despacho&.persisted? && asiento_despacho.estado && asiento_despacho.is_validated
                        raise ReglaIncompletaError, ['El despacho asignado no conserva un asiento COGS histórico activo y validado.']
                      end
                      historicas = asiento_despacho.detalles_asientos_contables.where(
                        rol_contable: rol, origen_detalle_type: 'DetalleConduce', origen_detalle_id: despacho.id
                      ).to_a
                      lado_original = rol == 'costo_ventas' ? :valor_debito : :valor_credito
                      unless historicas.one? && historicas.first.public_send(lado_original).to_d.positive? && historicas.first.cuenta_contable_auxiliar_id.present?
                        raise ReglaIncompletaError, ["El asiento del despacho no conserva una cuenta histórica única para el rol #{rol}."]
                      end
                      source_line = historicas.first
                      account_snapshot_id = rol == 'costo_ventas' ? asignacion.cuenta_contable_costo_ventas_id : asignacion.cuenta_contable_contrapartida_id
                      raise ReglaIncompletaError, ["La cuenta histórica del rol #{rol} difiere del snapshot persistido en la asignación."] unless
                        source_line.cuenta_contable_auxiliar_id.to_s == account_snapshot_id.to_s
                    end
                    cuenta_despacho = CuentaContable.find_by(id: account_snapshot_id, estado: true, is_control: false)
                    control_despacho = CuentaContable.find_by(id: cuenta_despacho&.cuenta_control_id, estado: true, is_control: true)
                    raise ReglaIncompletaError, ["La cuenta histórica del rol #{rol} ya no está activa o no existe."] unless cuenta_despacho && control_despacho

                    lineas << {
                      orden: lineas.length + 1,
                      cuenta_contable_auxiliar_id: cuenta_despacho.id,
                      cuenta_contable_control_id: control_despacho.id,
                      valor_debito: linea_plantilla.lado == 'debito' ? monto_despacho : nil,
                      valor_credito: linea_plantilla.lado == 'credito' ? monto_despacho : nil,
                      cuenta_comun: source_line.cuenta_comun == true,
                      rol_contable: rol,
                      tercero_type: nota.cliente&.class&.base_class&.name,
                      tercero_id: nota.cliente_id,
                      origen_type: 'Nota',
                      origen_id: nota.id,
                      origen_detalle_type: 'DetalleFacturaNota',
                      origen_detalle_id: detalle_nota.id,
                      entidad_type: source_line.entidad_type,
                      entidad_id: source_line.entidad_id
                    }
                  end
                  next
                end
                raise ReglaIncompletaError, ['No se encontró el asiento COGS histórico de la factura para contabilizar el retorno.'] unless asiento_cogs&.persisted?

                movimientos_wac = MovimientoInventarioValorizado.where(
                  origen_type: 'Nota', origen_id: nota.id,
                  origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: detalle_nota.id,
                  tipo: 'devolucion_venta', direccion: 'entrada', reversa_de_id: nil
                ).order(:id).to_a
                raise ReglaIncompletaError, ['La devolución no tiene un único movimiento WAC ligado a la línea de nota.'] unless movimientos_wac.one?
                detalle_historico_cogs = asiento_cogs.detalles_asientos_contables.where(
                  rol_contable: rol, origen_detalle_type: 'DetalleFactura', origen_detalle_id: fuente.id
                ).to_a
                raise ReglaIncompletaError, ["La factura original no conserva una cuenta histórica única para el rol #{rol}."] unless detalle_historico_cogs.one?
                detalle_historico = detalle_historico_cogs.first
                monto = decimal!(movimientos_wac.first.valor_funcional, 'costo valorizado devuelto')
                raise ReglaIncompletaError, ['El costo valorizado devuelto no es positivo.'] unless monto.positive?
              else
              detalle_historico = if %w[ingreso_ventas descuento_ventas].include?(rol)
                filas = asiento_origen.detalles_asientos_contables.where(rol_contable: rol, origen_detalle_type: 'DetalleFactura', origen_detalle_id: fuente.id).to_a
                filas.one? ? filas.first : nil
              else
                filas = asiento_origen.detalles_asientos_contables.where(rol_contable: rol).to_a
                filas.one? ? filas.first : nil
              end
              if detalle_historico.nil? && %w[descuento_ventas itbis_ventas].include?(rol)
                next
              end
              raise ReglaIncompletaError, ["No se resolvió una cuenta histórica única para el rol #{rol} de la factura ##{factura.id}."] unless detalle_historico

              if ajuste
                monto = case rol
                when 'ingreso_ventas' then importe_ingreso_ajuste
                when 'descuento_ventas' then ajuste_descuento
                when 'itbis_ventas' then ajuste_itbis
                when 'cuenta_por_cobrar' then ajuste_total
                end
              else
                original = case rol
                when 'ingreso_ventas' then decimal!(detalle_historico.valor_credito, 'importe histórico de ventas')
                when 'descuento_ventas' then decimal!(detalle_historico.valor_debito, 'importe histórico de descuento')
                when 'itbis_ventas' then importe_detalle_nota!(detalle_nota, :itbis_real)
                when 'cuenta_por_cobrar' then importe_detalle_nota!(detalle_nota, :total)
                end
                if rol == 'itbis_ventas'
                  monto = importe_detalle_nota!(detalle_nota, :itbis_real)
                elsif rol == 'descuento_ventas'
                  monto = importe_detalle_nota!(detalle_nota, :descuento_real)
                elsif rol == 'cuenta_por_cobrar'
                  monto = original
                else
                  monto_total = distribuir(original, proporcion)
                  monto_previo = distribuir(original, anterior)
                  monto = monto_total - monto_previo
                end
              end
              end
              next if monto.zero? && (linea_plantilla.omitir_si_cero || rol == 'itbis_ventas')
              raise ReglaIncompletaError, ["El rol #{rol} no tiene importe positivo para revertir en la factura ##{factura.id}."] unless monto.positive?

              cuenta = CuentaContable.find_by(id: detalle_historico.cuenta_contable_auxiliar_id, estado: true, is_control: false)
              raise ReglaIncompletaError, ["La cuenta histórica del rol #{rol} ya no está activa o no existe."] unless cuenta
              control = CuentaContable.find_by(id: cuenta.cuenta_control_id, estado: true, is_control: true)
              raise ReglaIncompletaError, ["La cuenta histórica del rol #{rol} no tiene una cuenta control activa."] unless control

              lineas << {
                orden: lineas.length + 1,
                cuenta_contable_auxiliar_id: cuenta.id,
                cuenta_contable_control_id: control.id,
                valor_debito: linea_plantilla.lado == 'debito' ? monto : nil,
                valor_credito: linea_plantilla.lado == 'credito' ? monto : nil,
                cuenta_comun: detalle_historico.cuenta_comun == true,
                rol_contable: rol,
                tercero_type: nota.cliente&.class&.base_class&.name,
                tercero_id: nota.cliente_id,
                origen_type: 'Nota',
                origen_id: nota.id,
                origen_detalle_type: 'DetalleFacturaNota',
                origen_detalle_id: detalle_nota.id,
                entidad_type: detalle_historico.entidad_type,
                entidad_id: detalle_historico.entidad_id
              }
            end
          end
        end
        if contado && !solo_costo
          linea_saldo = plantilla.lineas_plantillas_asientos_automaticos.find { |l| l.selector_key == 'saldo_favor_cliente' }
          cuenta = linea_saldo&.cuenta_contable
          control = cuenta&.cuenta_control
          unless cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == 'C' &&
              cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 2 && control&.estado? && control.is_control &&
              control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
            raise ReglaIncompletaError, ['Configure una cuenta auxiliar de pasivo activa para el saldo a favor.']
          end
          lineas << { orden: lineas.length + 1, cuenta_contable_auxiliar_id: cuenta.id, cuenta_contable_control_id: control.id,
            valor_credito: nota.total.to_d.abs, rol_contable: 'saldo_favor_cliente', cuenta_comun: false,
            tercero_type: 'Cliente', tercero_id: nota.cliente_id, origen_type: 'Nota', origen_id: nota.id }
        end
        raise ReglaIncompletaError, ['La plantilla no produjo líneas para contabilizar la nota de crédito.'] if lineas.empty?
        fecha = nota.fecha_equivalente.to_date
        debitos = lineas.sum { |linea| linea[:valor_debito] || BigDecimal('0') }
        creditos = lineas.sum { |linea| linea[:valor_credito] || BigDecimal('0') }
        raise AsientoDesbalanceadoError, 'El asiento de la nota de crédito histórica no está balanceado.' unless debitos == creditos

        {
          evento_key: contado ? EVENTO_CONTADO : EVENTO_KEY,
          origen_type: 'Nota',
          origen_id: nota.id,
          revision: 1,
          plantilla_key: plantilla.key,
          plantilla_version: plantilla.version,
          fecha: fecha,
          total_debito: debitos,
          total_credito: creditos,
          lineas: lineas,
          idempotency_key: IdentidadEvento.clave(evento_key: contado ? EVENTO_CONTADO : EVENTO_KEY, origen_type: 'Nota', origen_id: nota.id, revision: 1),
          fingerprint: nil
        }.tap do |propuesta|
          propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        end
      end

      def distribuir(importe, proporcion)
        (importe * proporcion).round(2, BigDecimal::ROUND_HALF_UP)
      end

      def validar_importe_nota!(recibido, esperado, mensaje)
        recibido_decimal = decimal!(recibido, 'importe recibido de nota')
        raise ReglaIncompletaError, [mensaje] unless recibido_decimal.round(2, BigDecimal::ROUND_HALF_UP) == esperado.round(2, BigDecimal::ROUND_HALF_UP)
      end

      def decimal!(value, label)
        decimal = BigDecimal(value.to_s)
        raise ReglaIncompletaError, ["El #{label} no es un importe decimal finito."] unless decimal.finite? && !decimal.negative?

        decimal
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ["El #{label} no es un importe decimal válido."]
      end
    end
  end
end
