require 'bigdecimal'
require 'digest'

module Contabilidad
  module AsientosAutomaticos
    class NotaCreditoCompraFx
      EVENTO_KEY = 'nota_credito_compra_fx'.freeze
      ROLES = %w[cuenta_por_pagar_fx inventario itbis_compras descuento_compras compras diferencia_wac_debito diferencia_wac_credito].freeze

      def procesar!(nota:, usuario_creador_id:)
        ActiveRecord::Base.transaction do
          # Keep the same lock order as the FX CxP payment/reversal writers. In
          # particular, do not hold the note row while waiting for the global
          # CxP lock in RegistrarNotaCreditoCompraCxpFx.
          Inventario::Ledger.lock!
          AdvisoryLock.acquire!(Contabilidad::RegistrarNotaCreditoCompraCxpFx::LOCK_GLOBAL)
          nota = NotaCreditoCompra.lock.includes(:detalles, :disposicion_local).find(nota.id)
          factura = CabeceraFactura.lock.find(nota.cabecera_factura_id)
          AdvisoryLock.acquire!("#{Contabilidad::RegistrarNotaCreditoCompraCxpFx::LOCK_PREFIX}:#{factura.id}")
          existente = ContabilizacionAutomatica.lock.find_by(evento_key: EVENTO_KEY, origen_type: nota.class.name,
            origen_id: nota.id, revision: 1, estado: 'procesada')
          if existente&.procesada_historicamente?
            partida = PartidaCuentaPagarDivisa.find_by(evento: 'nota_credito_compra', nota_credito_compra_id: nota.id)
            raise ReglaIncompletaError, ['Existe un posting procesado sin su partida CxP FX; se bloqueó el reintento por inconsistencia.'] unless partida
            next existente.cabeza_asiento_contable
          end
          validar_nota!(nota)
          plantilla = plantilla_vigente!(nota)
          movimientos_wac = registrar_devoluciones_fisicas!(nota, usuario_creador_id)
          diferencia_wac = diferencia_wac_historica!(nota, movimientos_wac)
          validar_roles_diferencia_wac!(plantilla, diferencia_wac)
          cargo_no_recuperado = Contabilidad::CargoNoRecuperadoNotaCompra.calcular!(nota, plantilla)
          importes_por_detalle = nota.detalles.each_with_object({}) do |detalle, valores|
            tasa = BigDecimal(detalle.tasa_factura_snapshot.to_s)
            wac = movimientos_wac[detalle.id]
            valores["DetalleNotaCreditoCompra:#{detalle.id}"] = {
              valor_funcional: wac ? wac.valor_funcional : (BigDecimal(detalle.importe_base.to_s) * tasa).round(6, BigDecimal::ROUND_HALF_UP),
              wac_devolucion_compra: wac ? wac.valor_funcional : (BigDecimal(detalle.importe_base.to_s) * tasa).round(6, BigDecimal::ROUND_HALF_UP),
              total: (BigDecimal(detalle.importe_total.to_s) * tasa).round(6, BigDecimal::ROUND_HALF_UP),
              itbis: (BigDecimal(detalle.importe_itbis.to_s) * tasa).round(6, BigDecimal::ROUND_HALF_UP),
              descuento_valor: (BigDecimal(detalle.importe_descuento.to_s) * tasa).round(6, BigDecimal::ROUND_HALF_UP)
            }
          end
          propuesta = Generador.new.proponer(
            plantilla: plantilla, fecha: nota.fecha_equivalente, evento_key: EVENTO_KEY,
            origen_type: nota.class.name, origen_id: nota.id, revision: 1,
            importes: {
              total: nota.importe_funcional_estimado,
              cargo_no_recuperado_compra: cargo_no_recuperado,
              diferencia_wac_debito: [diferencia_wac, BigDecimal('0')].max,
              diferencia_wac_credito: [-diferencia_wac, BigDecimal('0')].max
            },
            importes_por_detalle: importes_por_detalle,
            contexto: { nota_credito_compra: nota, factura_origen: nota.cabecera_factura,
              tercero: nota.suplidor, entidad: nota.suplidor, detalles: nota.detalles.to_a }
          )
          asiento = Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: usuario_creador_id,
            comentario: "Nota de crédito de compra FX ##{nota.id}")
          Contabilidad::RegistrarNotaCreditoCompraCxpFx.call(nota_id: nota.id)
          asiento
        end
      rescue PeriodoFiscal::PeriodoCerradoError, ErrorPersistencia, CuentaNoResueltaError,
        AsientoDesbalanceadoError, Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion,
        Contabilidad::RegistrarNotaCreditoCompraCxpFx::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
        raise ReglaIncompletaError, [error.message]
      end

      # La devolución física utiliza el mismo ledger para compras locales y FX.
      def registrar_devoluciones!(nota, actor_id)
        registrar_devoluciones_fisicas!(nota, actor_id)
      end

      def revertir_devoluciones!(nota, fecha:, actor:)
        revertir_devoluciones_fisicas!(nota, fecha: fecha, actor: actor)
      end

      def revertir!(nota:, fecha_efectiva:, motivo:, actor:, evento_key: EVENTO_KEY)
        ActiveRecord::Base.transaction do
          Inventario::Ledger.lock!
          nota = NotaCreditoCompra.lock.find(nota.id)
          raise ReglaIncompletaError, ['La reversa requiere una nota previamente contabilizada.'] unless nota.contabilizada?
          original = ContabilizacionAutomatica.lock.find_by!(evento_key: evento_key,
            origen_type: nota.class.name, origen_id: nota.id, revision: 1, estado: 'procesada')
          asiento_original = original.cabeza_asiento_contable
          raise ReglaIncompletaError, ['El asiento original debe estar procesado y validado para revertir.'] unless
            original.procesada_historicamente? && asiento_original&.estado? && asiento_original.is_validated?
          fecha = Date.iso8601(fecha_efectiva.to_s)
          PeriodoFiscal.with_open_period_for!(fecha)
          revertir_devoluciones_fisicas!(nota, fecha: fecha, actor: actor)
          lineas = asiento_original.detalles_asientos_contables.order(:id).map.with_index do |linea, index|
            cuenta = CuentaContable.find_by(id: linea.cuenta_contable_auxiliar_id, estado: true, is_control: false)
            raise ReglaIncompletaError, ['Una cuenta histórica ya no está disponible para la reversa exacta.'] unless cuenta
            { orden: index + 1, concepto: "Reversa #{linea.rol_contable}", cuenta_contable_auxiliar_id: cuenta.id,
              cuenta_contable_control_id: cuenta.cuenta_control_id, valor_debito: linea.valor_credito,
              valor_credito: linea.valor_debito, cuenta_comun: linea.cuenta_comun, rol_contable: linea.rol_contable,
              tercero_type: linea.tercero_type, tercero_id: linea.tercero_id, entidad_type: linea.entidad_type,
              entidad_id: linea.entidad_id, origen_type: nota.class.name, origen_id: nota.id,
              origen_detalle_type: linea.origen_detalle_type, origen_detalle_id: linea.origen_detalle_id }
          end
          identidad = { evento_key: "#{evento_key}_reversa", origen_type: nota.class.name, origen_id: nota.id, revision: 1 }
          propuesta = identidad.merge(plantilla_key: original.plantilla_key, plantilla_version: original.plantilla_version,
            fecha: fecha, lineas: lineas,
            total_debito: lineas.sum { |linea| BigDecimal((linea[:valor_debito] || 0).to_s) },
            total_credito: lineas.sum { |linea| BigDecimal((linea[:valor_credito] || 0).to_s) })
          propuesta[:idempotency_key] = IdentidadEvento.clave(**identidad)
          propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
          Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
            comentario: "Reversa de nota de crédito de compra FX ##{nota.id}: #{motivo}"[0, 255])
        end
      rescue ArgumentError, PeriodoFiscal::PeriodoCerradoError, ErrorPersistencia => error
        raise ReglaIncompletaError, [error.message]
      end

      private

      def validar_nota!(nota)
        raise ReglaIncompletaError, ['La nota ya fue dispuesta localmente y no puede contabilizarse.'] if nota.dispuesta?
        raise ReglaIncompletaError, ['La nota debe conservar detalles completos para poder contabilizarse.'] if nota.detalles.empty?
        factura = nota.cabecera_factura
        unless factura&.estado? && factura.tipo.to_s.casecmp('compra').zero? && factura.divisa&.estado? && !factura.divisa.is_principal
          raise ReglaIncompletaError, ['La nota requiere una factura FX activa como origen.']
        end
        PeriodoFiscal.with_open_period_for!(nota.fecha_equivalente)
      end

      def plantilla_vigente!(nota)
        plantillas = PlantillaAsientoAutomatico.vigente(EVENTO_KEY, nota.fecha_equivalente).to_a
        raise ReglaIncompletaError, ['No existe plantilla activa para NC de compra FX. Configure y publique la plantilla antes de contabilizar.'] unless plantillas.one?
        plantillas.first.validar_completa!
        plantillas.first
      end

      def diferencia_wac_historica!(nota, movimientos_wac)
        movimientos_wac.sum(BigDecimal('0')) do |detalle_id, movimiento|
          detalle = nota.detalles.find { |linea| linea.id == detalle_id }
          posting = ContabilizacionAutomatica.includes(:cabeza_asiento_contable).find_by(
            evento_key: 'factura_compra_credito_extranjera', origen_type: 'CabeceraFactura',
            origen_id: nota.cabecera_factura_id, revision: 1, estado: 'procesada'
          )
          asiento = posting&.cabeza_asiento_contable
          lineas = asiento&.detalles_asientos_contables&.where(
            origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle&.detalle_factura_id,
            rol_contable: 'inventario'
          )&.to_a || []
          lineas.select! { |linea| linea.valor_debito.to_d.positive? && linea.valor_credito.to_d.zero? }
          unless posting&.procesada_historicamente? && lineas.one?
            raise ReglaIncompletaError, ['No existe un débito histórico único de inventario por detalle para comparar el WAC de devolución.']
          end

          cantidad_devuelta = detalle&.cantidad_base&.to_d
          cantidad_original = detalle&.cantidad_base_origen_snapshot&.to_d
          unless cantidad_devuelta&.positive? && cantidad_original&.positive? && cantidad_devuelta <= cantidad_original
            raise ReglaIncompletaError, ['La devolución física no conserva cantidades válidas para prorratear el valor histórico de inventario.']
          end

          valor_historico_devuelto = (
            lineas.first.valor_debito.to_d * cantidad_devuelta / cantidad_original
          ).round(6, BigDecimal::ROUND_HALF_UP)
          (movimiento.valor_funcional.to_d - valor_historico_devuelto).round(6, BigDecimal::ROUND_HALF_UP)
        end.round(6, BigDecimal::ROUND_HALF_UP)
      end

      def validar_roles_diferencia_wac!(plantilla, diferencia)
        return if diferencia.zero?

        rol_requerido = diferencia.positive? ? 'diferencia_wac_debito' : 'diferencia_wac_credito'
        rol_disponible = plantilla.lineas_plantillas_asientos_automaticos.any? do |linea|
          linea.rol_contable_semantico == rol_requerido && linea.selector_tipo == 'cuenta_fija' &&
            linea.cuenta_contable&.estado? && !linea.cuenta_contable.is_control
        end
        return if rol_disponible

        raise ReglaIncompletaError, [
          "La devolución WAC difiere del valor histórico; el contador debe configurar una cuenta fija para #{rol_requerido}."
        ]
      end

      def registrar_devoluciones_fisicas!(nota, actor_id)
        detalles = nota.detalles.select { |detalle| detalle.naturaleza == 'devolucion_fisica' }
        return {} if detalles.empty?
        # El lock del ledger precede al de configuración, como en la compra.
        # La política no puede cambiar entre líneas de la misma devolución.
        Inventario::Ledger.lock!
        configuracion = Inventario::CompraValorizada.bloquear_configuracion_para_transaccion!
        politica = configuracion&.devoluciones_compra
        unless ConfiguracionInventarioCosteo::DEVOLUCIONES_COMPRA.include?(politica)
          raise ReglaIncompletaError, ['Configure la política de devolución de compra antes de contabilizar una devolución física.']
        end
        actor = User.find(actor_id)
        resultados = {}
        detalles.each do |detalle|
          existente = detalle.movimiento_wac_devolucion
          if existente
            raise ReglaIncompletaError, ['La devolución física ya tiene un movimiento WAC; no se puede volver a contabilizar.']
          end
          articulo_id = detalle.detalle_factura.articulo_id
          articulo = Articulo.lock.find(articulo_id)
          saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: articulo_id)
          unless saldo && saldo.cantidad_base.to_d == articulo.existencia.to_d
            raise ReglaIncompletaError, ['La existencia física y el saldo WAC deben coincidir antes de devolver la compra.']
          end
          fuente = detalle.movimiento_inventario_valorizado
          raise ReglaIncompletaError, ['La línea física no conserva el movimiento WAC original de compra.'] unless
            fuente&.tipo == 'compra' && fuente.direccion == 'entrada' && fuente.articulo_id == articulo.id &&
            fuente.origen_type == 'CabeceraFactura' && fuente.origen_id == nota.cabecera_factura_id &&
            fuente.origen_detalle_type == 'DetalleFactura' && fuente.origen_detalle_id == detalle.detalle_factura_id &&
            detalle.cantidad_base.to_d.positive? && detalle.cantidad_base.to_d <= fuente.cantidad_base.to_d
          costo = politica == 'revertir_costo_origen' ? fuente.costo_unitario_funcional : nil
          valor = costo ? (costo.to_d * detalle.cantidad_base.to_d).round(Inventario::LedgerValorizado::DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP) : nil
          wac = Inventario::LedgerValorizado.registrar!(
            articulo: articulo, origen: nota, origen_detalle: detalle, direccion: 'salida', tipo: 'devolucion_compra',
            fecha_efectiva: nota.fecha_equivalente, cantidad_base: detalle.cantidad_base, costo_unitario_funcional: costo,
            valor_funcional_snapshot: valor, actor: actor, request_key: "nota-compra-wac:#{nota.id}:#{detalle.id}"
          ).movimiento
          detalle.update!(movimiento_wac_devolucion: wac)
          key = "nota-compra-fisico:#{nota.id}:#{detalle.id}"
          fingerprint = Digest::SHA256.hexdigest([nota.id, detalle.id, articulo.id, detalle.cantidad_base, nota.fecha_equivalente, wac.id].join(':'))
          respuesta = Inventario::MovimientoFisico.aplicar(
            movimiento: { 'articulo_id' => articulo.id, 'cantidad' => detalle.cantidad_base,
              'cantidad_en_unidades' => detalle.cantidad_base, 'medida' => detalle.unidad_origen_snapshot,
              'motivo' => "Devolución de compra FX ##{nota.id}, línea ##{detalle.detalle_factura_id}" },
            operador: '-', fecha_movimiento: nota.fecha_equivalente.strftime('%d/%m/%Y'), accion: 'movimiento', padre: nil,
            origen: nota, detalle_origen: detalle, actor: actor, evento: 'nota_credito_compra_devolucion',
            request_key: key, request_fingerprint: fingerprint
          )
          raise ReglaIncompletaError, respuesta.get_msgs.to_a.join(' ').presence || 'No se pudo registrar la salida física de la devolución.' unless respuesta.status_valid
          resultados[detalle.id] = wac
        end
        resultados
      rescue Inventario::LedgerValorizado::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
        raise ReglaIncompletaError, [error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message]
      end

      def revertir_devoluciones_fisicas!(nota, fecha:, actor:)
        pares = nota.detalles.where(naturaleza: 'devolucion_fisica').order(:id).map do |detalle|
          wac = detalle.movimiento_wac_devolucion
          raise ReglaIncompletaError, ['La devolución física no conserva su movimiento WAC para reversar.'] unless wac&.persisted? && wac.reverso.blank?
          fisico = MovimientosInventario.lock.find_by(evento: 'nota_credito_compra_devolucion',
            origen_type: nota.class.name, origen_id: nota.id, origen_detalle_type: detalle.class.name,
            origen_detalle_id: detalle.id)
          raise ReglaIncompletaError, ['La devolución física no conserva su movimiento de existencia para reversar.'] unless fisico&.persisted? && fisico.reversa.blank?
          articulo_id = detalle.detalle_factura.articulo_id
          unless fisico.articulo_id == articulo_id && wac.articulo_id == articulo_id &&
                 fisico.fecha_efectiva.present? && fisico.fecha_efectiva.to_date == wac.fecha_efectiva &&
                 fisico.cantidad_en_unidades.to_d == wac.cantidad_base.to_d
            raise ReglaIncompletaError, ['Los movimientos físico y WAC de la devolución no coinciden.']
          end
          [detalle, wac, fisico]
        end
        return if pares.empty?

        # Validate the entire physical suffix before appending any reversals.
        # Reversing one line adds a new movement, so checking each original as
        # the latest after that write would reject another line of the same item.
        pares.group_by { |_, wac, _| wac.articulo_id }.each do |articulo_id, filas|
          orden = filas.sort_by { |_, wac, _| [wac.fecha_efectiva, wac.id] }
          fisicos = orden.map(&:last)
          unless fisicos.sort_by { |fisico| [fisico.fecha_efectiva, fisico.id] }.map(&:id) == fisicos.map(&:id)
            raise ReglaIncompletaError, ['El orden físico y WAC de la devolución no coincide.']
          end
          primero = fisicos.first
          sufijo = MovimientosInventario.where(articulo_id: articulo_id)
            .where('fecha_efectiva > :fecha OR (fecha_efectiva = :fecha AND id >= :id) OR (fecha_efectiva IS NULL AND id >= :id)',
              fecha: primero.fecha_efectiva, id: primero.id).order(:fecha_efectiva, :id).lock.to_a
          ids_lote = fisicos.map(&:id)
          por_id = sufijo.index_by(&:id)
          compensados = sufijo.select { |m| m.evento == 'nota_credito_compra_reversa' }.filter_map do |reversa|
            original = por_id[reversa.reversa_de_id]
            detalle = original&.origen_detalle
            wac = detalle&.respond_to?(:movimiento_wac_devolucion) && detalle.movimiento_wac_devolucion
            next unless original && !ids_lote.include?(original.id) && original.evento == 'nota_credito_compra_devolucion' &&
              original.origen_type == reversa.origen_type && original.origen_id == reversa.origen_id &&
              original.origen_detalle_type == reversa.origen_detalle_type && original.origen_detalle_id == reversa.origen_detalle_id &&
              original.cantidad_en_unidades.to_d == reversa.cantidad_en_unidades.to_d &&
              OperadoresMovimiento.return_operador(original.accion) == '-' && OperadoresMovimiento.return_operador(reversa.accion) == '+' &&
              wac && wac.reverso&.reversa_de_id == wac.id && reversa.fecha_efectiva >= original.fecha_efectiva

            [original.id, reversa.id]
          end.flatten
          unless ids_lote.all? { |id| por_id[id] && por_id[id].reversa.blank? } &&
              sufijo.all? { |m| ids_lote.include?(m.id) || compensados.include?(m.id) }
            raise ReglaIncompletaError, ['Hay movimientos físicos posteriores; reviértalos antes de revertir esta devolución.']
          end
        end

        detalles_por_wac = pares.to_h { |detalle, wac, _| [wac.id, detalle] }
        Inventario::LedgerValorizado.revertir_lote!(movimientos: pares.map { |_, wac, _| wac },
          fecha_efectiva: fecha, actor: actor, request_key_prefix: 'nota-compra-wac-reversa', tipo_esperado: 'devolucion_compra') do |wac|
          "nota-compra-wac-reversa:#{nota.id}:#{detalles_por_wac.fetch(wac.id).id}"
        end
        pares.each { |_, wac, _| wac.reload }

        pares.sort_by { |_, wac, _| [wac.articulo_id, wac.fecha_efectiva, wac.id] }.reverse_each do |detalle, _, fisico|
          articulo_id = fisico.articulo_id
          respuesta = Inventario::MovimientoFisico.aplicar(
            movimiento: { 'articulo_id' => articulo_id, 'cantidad' => fisico.cantidad_en_unidades,
              'cantidad_en_unidades' => fisico.cantidad_en_unidades, 'medida' => detalle.unidad_origen_snapshot,
              'motivo' => "Reversa de devolución de compra FX ##{nota.id}, línea ##{detalle.detalle_factura_id}" },
            operador: '+', fecha_movimiento: fecha.strftime('%d/%m/%Y'), accion: 'movimiento', padre: nil,
            origen: nota, detalle_origen: detalle, actor: actor, reversa_de: fisico, evento: 'nota_credito_compra_reversa',
            request_key: "nota-compra-fisico-reversa:#{nota.id}:#{detalle.id}",
            request_fingerprint: Digest::SHA256.hexdigest([nota.id, detalle.id, fisico.id, fecha.iso8601].join(':'))
          )
          raise ReglaIncompletaError, respuesta.get_msgs.to_a.join(' ').presence || 'No se pudo reponer la existencia física al reversar.' unless respuesta.status_valid
        end
      rescue Inventario::LedgerValorizado::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
        raise ReglaIncompletaError, [error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message]
      end
    end
  end
end
