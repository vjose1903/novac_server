require 'bigdecimal'

module Inventario
  # Batch cancellation writer for note allocations. Deliberately unreachable
  # until the full NOTE cancellation path and independent QA open its gates.
  class AnuladorNotaConFaltantes
    class Error < StandardError; end

    HABILITADA = PoliticaFaltantes::HABILITADA
    CONTEXTO_OPERATIVO_KEY = :anulacion_nota_con_faltantes_interna
    LOCK_GLOBAL_KEY = :anulacion_nota_con_faltantes_lock

    def self.operativa?
      HABILITADA && AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA &&
        Inventario::AsignadorFaltantesNotaCredito::WRITER_HABILITADO &&
        Inventario::AsignadorFaltantesNotaCredito::WRITER_REGULARIZADO_HABILITADO &&
        ReversionAsignacionRegularizacionFaltante::HABILITADA
    end

    # `finalizar_nota` must apply the inactive state and durable cancellation
    # receipt inside the caller's transaction. The receipt is verified from the
    # idempotency table; a truthy callback result alone never proves success.
    # This writer never creates the global journal reversal; it verifies the
    # one already posted.
    def anular!(nota:, actor:, fecha_efectiva:, request_key:, motivo_anulacion:, finalizar_nota:)
      raise Error, 'La anulación por lote de notas con faltantes sigue cerrada hasta completar su integración y QA.' unless self.class.operativa?
      raise Error, 'La anulación requiere una transacción exterior abierta.' unless ActiveRecord::Base.connection.transaction_open?
      raise Error, 'Debe proveerse la finalización atómica de nota y receipt.' unless finalizar_nota.respond_to?(:call)
      raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?

      fecha = fecha_efectiva.to_date
      key = request_key.to_s.strip
      raise Error, 'La clave de idempotencia del lote es obligatoria.' if key.blank? || key.length > 72
      motivo = motivo_anulacion.to_s.strip
      raise Error, 'Debe indicar el motivo de la anulación.' if motivo.blank?

      contexto_previo = Thread.current[CONTEXTO_OPERATIVO_KEY]
      lock_previo = Thread.current[LOCK_GLOBAL_KEY]
      Thread.current[CONTEXTO_OPERATIVO_KEY] = true
      Thread.current[LOCK_GLOBAL_KEY] = true
      ActiveRecord::Base.transaction do
        Inventario::Ledger.lock!
        nota = Nota.lock.find(nota.id)
        unless nota.estado?
          next replay_sellada!(nota: nota, actor: actor, fecha: fecha, request_key: key,
            motivo_anulacion: motivo)
        end
        validar_nota!(nota, actor: actor, fecha: fecha)
        rechazar_receipt_preexistente!(nota: nota, actor: actor, request_key: key, motivo: motivo)
        plan = PreflightAnulacionNotaConFaltantes.prevalidar!(nota: nota, fecha_efectiva: fecha)
        raise Error, FaltanteInventarioValorizado::NOTA_CREDITO_BLOQUEADA_MESSAGE if plan[:lineas].blank?

        detalle_ids = plan[:lineas].map { |linea| linea.fetch(:detalle_factura_nota_id) }
        asignaciones = AsignacionFaltanteNotaCredito.where(nota_id: nota.id, detalle_factura_nota_id: detalle_ids,
          tipo: 'asignacion').order(:id).lock.to_a
        validar_lote!(nota: nota, asignaciones: asignaciones, plan: plan)
        validar_facturas_sin_pagos!(nota)
        validar_posting_global!(nota, asignaciones)

        movimientos_cubiertos = asignaciones.select { |fila| fila.segmento == 'cubierto_wac' }
        fisicos_revertidos = revertir_fisicos_cubiertos!(nota: nota, actor: actor, fecha: fecha,
          asignaciones: movimientos_cubiertos, request_key: key)
        wac_revertido = revertir_wac_lote!(nota: nota, actor: actor, fecha: fecha,
          asignaciones: asignaciones, request_key: key)
        persistir_reversas_asignacion!(nota: nota, actor: actor, fecha: fecha, request_key: key,
          asignaciones: asignaciones.select { |fila| fila.segmento.in?(%w[cubierto_wac pendiente_no_entregado]) },
          fisicos: fisicos_revertidos, wac: wac_revertido)
        asignaciones.select { |a| a.segmento == 'pendiente_no_entregado' &&
          a.faltante_inventario_valorizado.politica_snapshot == 'permitir_con_ultimo_costo' }.each do |a|
          evidencia = EvidenciaUltimoCosto.find_by!(asignacion_faltante_nota_credito_id: a.id, tipo: 'nota_pendiente')
          inversa = AsignacionFaltanteNotaCredito.find_by!(reversa_de_id: a.id)
          UltimoCosto.revertir!(evidencia: evidencia, actor: actor, fecha: fecha, origen: inversa)
        end

        finalizar_nota.call(nota, fecha, key, motivo)
        nota.reload
        unless nota.estado == false && nota.anulada_at.present? && nota.anulada_por_id == actor.id
          raise Error, 'La finalización debe dejar la nota inactiva y con su auditoría antes de completar la transacción.'
        end
        raise Error, 'La nota finalizada no conserva el motivo solicitado.' unless nota.motivo_anulacion.to_s == motivo
        validar_receipt_anulacion!(nota: nota, actor: actor, request_key: key, motivo: motivo)

        { nota_id: nota.id, fecha_efectiva: fecha, asignaciones_revertidas: asignaciones.length }
      end
    ensure
      Thread.current[CONTEXTO_OPERATIVO_KEY] = contexto_previo
      Thread.current[LOCK_GLOBAL_KEY] = lock_previo
    end

    # Historical proof used by later compensations; never replays the cancellation.
    def verificar_receipt_historica!(nota:)
      raise Error, 'La nota no conserva su anulación auditada.' unless
        nota.estado == false && nota.anulada_at.present? && nota.anulada_por_id.present? && nota.motivo_anulacion.present?

      receipts = Inventario::IdempotencyRequest.lock.where(entity_type: 'nota', action: 'cancel', record_id: nota.id).to_a
      actor = User.find_by(id: nota.anulada_por_id)
      raise Error, 'La anulación no conserva una receipt y un actor únicos.' unless receipts.one? && actor

      validar_receipt_anulacion!(nota: nota, actor: actor, request_key: receipts.first.idempotency_key,
        motivo: nota.motivo_anulacion.to_s)
    end

    private

    def validar_nota!(nota, actor:, fecha:)
      raise Error, 'Solo se admite una nota de crédito normal activa.' unless
        nota.estado? && nota.anulada_at.blank? && nota.tipo_factura_id.to_i == TiposNotasId.credito.to_i &&
        nota.serie.to_s != SerieFactura.electronica.to_s
      raise Error, 'La fecha efectiva no puede ser anterior a la fecha de la nota.' if
        nota.fecha_equivalente.blank? || fecha < nota.fecha_equivalente.to_date
      raise Error, 'El actor no coincide con el usuario autenticado.' if
        Thread.current[:current_user].present? && Thread.current[:current_user]['id'].to_s != actor.id.to_s
      PeriodoFiscal.with_open_period_for!(fecha)
    rescue PeriodoFiscal::PeriodoCerradoError, UltimoCosto::Error => error
      raise Error, error.message
    end

    def validar_lote!(nota:, asignaciones:, plan:)
      ids_plan = plan[:lineas].flat_map { |linea| linea.fetch(:asignaciones).map { |row| row.fetch(:id) } }.sort
      raise Error, 'Las asignaciones cambiaron desde el preflight.' unless asignaciones.map(&:id).sort == ids_plan
      asignaciones.each do |fila|
        raise Error, 'El lote contiene una asignación no sellada, inválida o con reversa previa.' unless
          fila.nota_id == nota.id && fila.tipo == 'asignacion' && fila.estado == 'sellada' && fila.valid? &&
          ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila) == fila.cantidad_base.to_d &&
          fila.reversa.blank? && fila.reversion_regularizacion_parcial.blank?
      end

      true
    end

    def validar_facturas_sin_pagos!(nota)
      ids = FacturaAplicada.where(nota_id: nota.id).pluck(:cabecera_factura_id).uniq.sort
      facturas = CabeceraFactura.where(id: ids).order(:id).lock.to_a
      raise Error, 'Las facturas origen cambiaron durante la anulación.' unless facturas.map(&:id) == ids
      facturas.each do |factura|
        next unless factura.tipo.to_s.downcase == 'venta'

        tiene_pagos = factura.detalle_recibos.exists? || PagoFacturaDetalle.exists?(cabecera_factura_id: factura.id)
        if factura.is_contado || factura.pagada == true || tiene_pagos
          raise Error, 'No se anulan notas de ventas contado o con pagos/recibos desde el flujo de faltantes.'
        end
      end
      facturas
    end

    def validar_posting_global!(nota, asignaciones)
      original = ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta', origen_type: 'Nota',
        origen_id: nota.id, revision: 1, estado: 'procesada')
      reverse = ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta_reversion', origen_type: 'Nota',
        origen_id: nota.id, revision: 1, estado: 'procesada')
      requiere_asiento = original.present? || asignaciones.any? { |fila| fila.contabilidad_habilitada_snapshot == true }
      if requiere_asiento
        raise Error, 'El asiento inverso global de la nota debe estar procesado antes de revertir sus movimientos.' unless
          original&.procesada_historicamente? && reverse&.procesada_historicamente? &&
          ReversionAsignacionRegularizacionFaltante.posting_de_nota_revertido?(nota)
        asignaciones.select { |fila| fila.contabilidad_habilitada_snapshot == true }.each do |fila|
          if fila.segmento == 'pendiente_no_entregado' &&
              fila.faltante_inventario_valorizado.politica_snapshot == 'permitir_con_ultimo_costo'
            evidencia = EvidenciaUltimoCosto.find_by(asignacion_faltante_nota_credito_id: fila.id, tipo: 'nota_pendiente')
            raise Error, 'La nota no conserva su compensación provisional separada.' unless evidencia
            UltimoCosto.verificar_evidencia!(evidencia)
            filtros = { origen_type: 'Nota', origen_id: nota.id,
              origen_detalle_type: 'AsignacionFaltanteNotaCredito', origen_detalle_id: fila.id }
            [original, reverse].each do |posting|
              raise Error, 'El asiento global duplica el tramo provisional.' if
                posting.cabeza_asiento_contable.detalles_asientos_contables.where(filtros).exists?
            end
            next
          end
          raise Error, 'El asiento inverso global no contiene el reverso exacto del tramo de inventario/COGS.' unless
            ReversionAsignacionRegularizacionFaltante.posting_reversa_nota_exacta?(fila, reverse)
        end
      elsif reverse.present?
        raise Error, 'Existe un asiento inverso sin asiento original demostrable.'
      end
      reverse
    end

    def replay_sellada!(nota:, actor:, fecha:, request_key:, motivo_anulacion:)
      raise Error, 'La nota inactiva no coincide con una anulación completa de faltantes para esta clave.' unless
        nota.anulada_at.present? && nota.anulada_por_id == actor.id && nota.motivo_anulacion.to_s == motivo_anulacion
      validar_receipt_anulacion!(nota: nota, actor: actor, request_key: request_key, motivo: motivo_anulacion)
      originales = AsignacionFaltanteNotaCredito.where(nota_id: nota.id, tipo: 'asignacion')
        .order(:id).includes(:movimiento_fisico, :movimiento_wac, :reversion_regularizacion_parcial).lock.to_a
      raise Error, 'La nota no conserva asignaciones de faltantes para verificar el reintento.' if originales.empty?
      validar_posting_global!(nota, originales)

      originales.each do |fila|
        if fila.segmento == 'regularizado'
          reversion = ReversionAsignacionRegularizacionFaltante.lock.find_by(
            request_key: "#{request_key}:regularizado:#{fila.id}"
          )
          fingerprint = fingerprint_reversion_regularizada(fila, nota: nota, actor: actor, fecha: fecha)
          raise Error, 'El reintento no contiene la reversa regularizada sellada esperada.' unless
            reversion&.estado == 'sellada' && reversion.request_fingerprint == fingerprint &&
            reversion.exacta_para_asignacion_nc?(fila) && reversion.fecha_efectiva.to_date == fecha
        else
          reversa = AsignacionFaltanteNotaCredito.lock.find_by(request_key: "#{request_key}:allocation:#{fila.id}")
          raise Error, 'El reintento no contiene la reversa de asignación sellada esperada.' unless
            reversa&.tipo == 'reversa' && reversa.estado == 'sellada' && reversa.reversa_de_id == fila.id &&
            reversa.nota_id == nota.id && reversa.user_id == actor.id && reversa.fecha_efectiva.to_date == fecha &&
            reversa.detalle_factura_nota_id == fila.detalle_factura_nota_id &&
            reversa.faltante_inventario_valorizado_id == fila.faltante_inventario_valorizado_id &&
            reversa.segmento == fila.segmento && reversa.cantidad_base.to_d == fila.cantidad_base.to_d &&
            reversa.valor_wac_snapshot.to_d == fila.valor_wac_snapshot.to_d &&
            reversa.valor_funcional_cogs_snapshot.to_d == fila.valor_funcional_cogs_snapshot.to_d &&
            reversa.contabilidad_habilitada_snapshot == fila.contabilidad_habilitada_snapshot &&
            reversa.cuenta_contable_inventario_id == fila.cuenta_contable_inventario_id &&
            reversa.cuenta_contable_costo_ventas_id == fila.cuenta_contable_costo_ventas_id &&
            reversa.request_fingerprint == Inventario::Ledger.fingerprint(nota_id: nota.id, asignacion_id: fila.id,
              fecha_efectiva: fecha, actor_id: actor.id,
              movimiento_fisico_id: reversa.movimiento_fisico_id, movimiento_wac_id: reversa.movimiento_wac_id,
              segmento: fila.segmento) &&
            reversa.valid?
          validar_movimientos_reversa_sellada!(fila, reversa)
        end
      end

      { nota_id: nota.id, fecha_efectiva: fecha, asignaciones_revertidas: originales.length, replay: true }
    end

    def validar_receipt_anulacion!(nota:, actor:, request_key:, motivo:)
      fingerprint = receipt_fingerprint(nota: nota, actor: actor, motivo: motivo)
      receipt = Inventario::IdempotencyRequest.lock.find_by(entity_type: 'nota', action: 'cancel',
        idempotency_key: request_key)
      payload = receipt&.response_payload
      data = payload.is_a?(Hash) ? (payload['data'] || payload[:data]) : nil
      receipt_valida = receipt&.request_fingerprint == fingerprint && receipt.record_id == nota.id &&
        receipt.actor_id == actor.id && payload.is_a?(Hash) &&
        (payload['state'] || payload[:state]).to_s == 'succeeded' &&
        (payload['status'] || payload[:status]).to_i.between?(200, 299) && data.is_a?(Hash) &&
        (data['id'] || data[:id]).to_i == nota.id &&
        data.fetch('estado') { data[:estado] } == false &&
        (data['anulada_por_id'] || data[:anulada_por_id]).to_i == actor.id &&
        (data['motivo_anulacion'] || data[:motivo_anulacion]).to_s == motivo
      raise Error, 'Debe existir una receipt durable exacta de la anulación (nota/cancel, clave, huella, registro, actor y respuesta) dentro de la transacción.' unless receipt_valida

      receipt
    end

    def rechazar_receipt_preexistente!(nota:, actor:, request_key:, motivo:)
      receipt = Inventario::IdempotencyRequest.lock.find_by(entity_type: 'nota', action: 'cancel',
        idempotency_key: request_key)
      return if receipt.nil?

      Inventario::Idempotency.resolve!(receipt, receipt_fingerprint(nota: nota, actor: actor, motivo: motivo))
      raise Error, 'Ya existe una receipt de anulación para esta clave, pero la nota sigue activa; se requiere revisión del estado persistido.'
    rescue Inventario::Idempotency::Conflict => error
      raise Error, error.message
    end

    def receipt_fingerprint(nota:, actor:, motivo:)
      Inventario::Idempotency.fingerprint(
        'nota_id' => nota.id.to_i,
        'motivo_anulacion' => motivo,
        'actor_id' => actor.id.to_i
      )
    end

    def fingerprint_reversion_regularizada(asignacion, nota:, actor:, fecha:)
      regularizacion = asignacion.asignacion_regularizacion_faltante
      Inventario::Ledger.fingerprint(
        evento: Inventario::AsignadorFaltantesNotaCredito::EVENTO_REVERSA_REGULARIZACION_KEY,
        nota_id: nota.id, asignacion_nc_id: asignacion.id, regularizacion_id: regularizacion.id,
        cantidad_base: asignacion.cantidad_base.to_d, fecha_nota_snapshot: asignacion.fecha_efectiva.to_date,
        fecha_efectiva: fecha, actor_id: actor.id,
        movimiento_fisico_origen_id: asignacion.movimiento_fisico_id,
        movimiento_wac_origen_id: asignacion.movimiento_wac_id,
        cuenta_inventario_id: asignacion.cuenta_contable_inventario_id,
        cuenta_cogs_id: asignacion.cuenta_contable_costo_ventas_id,
        valor_wac: asignacion.valor_wac_snapshot.to_d,
        valor_cogs: asignacion.valor_funcional_cogs_snapshot.to_d,
        contabilidad: asignacion.contabilidad_habilitada_snapshot
      )
    end

    def validar_movimientos_reversa_sellada!(original, reversa)
      if original.segmento == 'cubierto_wac'
        fisico = reversa.movimiento_fisico
        wac = reversa.movimiento_wac
        raise Error, 'La reversa cubierta no contiene movimientos físicos/WAC exactos.' unless
          fisico&.reversa_de_id == original.movimiento_fisico_id &&
          OperadoresMovimiento.return_operador(fisico.accion) == '-' &&
          fisico.evento == 'nota_credito_anulacion' &&
          fisico.cantidad_en_unidades.to_d == original.movimiento_fisico.cantidad_en_unidades.to_d &&
          wac&.reversa_de_id == original.movimiento_wac_id &&
          LedgerValorizado.reversa_exacta?(original.movimiento_wac, wac)
      else
        raise Error, 'La reversa pendiente no debe tener movimientos físico/WAC.' if
          reversa.movimiento_fisico_id.present? || reversa.movimiento_wac_id.present?
      end
    end

    def revertir_fisicos_cubiertos!(nota:, actor:, fecha:, asignaciones:, request_key:)
      reversas = {}
      asignaciones.sort_by { |fila| [fila.movimiento_fisico.fecha_efectiva.to_date, fila.movimiento_fisico.id] }.reverse_each do |fila|
        source = fila.movimiento_fisico
        fingerprint = Inventario::Idempotency.fingerprint(nota_id: nota.id, asignacion_id: fila.id,
          source_id: source.id, fecha_efectiva: fecha, actor_id: actor.id)
        response = MovimientosInventario.movimientos_de_inventario(
          { 'articulo_id' => source.articulo_id, 'cantidad' => source.cantidad,
            'cantidad_en_unidades' => source.cantidad_en_unidades, 'medida' => source.medida,
            'motivo' => "Anulación NC ##{nota.id}" },
          '-', fecha.strftime('%d/%m/%Y'), TiposNotas.credito, nota,
          origen: nota, detalle_origen: fila.detalle_factura_nota,
          reversa_de: source, evento: 'nota_credito_anulacion',
          request_key: "#{request_key}:fisico:#{fila.id}", request_fingerprint: fingerprint
        )
        raise Error, response.get_msgs.to_a.join(' ').presence || 'No se pudo revertir el movimiento físico cubierto.' unless response.status_valid

        reversas[fila.id] = response.get_data
      end
      reversas
    end

    def revertir_wac_lote!(nota:, actor:, fecha:, asignaciones:, request_key:)
      wac_cubierto_revertido = {}
      asignaciones.group_by { |fila| fila.faltante_inventario_valorizado.articulo_id }.each do |articulo_id, filas_articulo|
        sources = filas_articulo.filter_map(&:movimiento_wac)
        ids_lote = sources.map(&:id).to_set
        neutral_ids = []
        sources.sort_by { |row| [row.fecha_efectiva.to_date, row.id] }.reverse_each do |source|
          fila = filas_articulo.find { |item| item.movimiento_wac_id == source.id }
          if fila.segmento == 'regularizado'
            reversion = Inventario::AsignadorFaltantesNotaCredito.new.revertir_regularizacion_parcial!(
              nota: nota, asignacion_nc: fila, actor: actor, fecha_efectiva: fecha,
              request_key: "#{request_key}:regularizado:#{fila.id}",
              batch_sibling_ids: filas_articulo.select { |item| item.segmento.in?(%w[cubierto_wac regularizado]) }
                .map(&:id)
            )
            neutral_ids << reversion.movimiento_wac_id
          else
            raise Error, 'El tramo cubierto contiene un WAC que no es una entrada de devolución.' unless
              source.tipo == 'devolucion_venta' && source.direccion == 'entrada'
            reversal = LedgerValorizado.revertir!(movimiento: source, fecha_efectiva: fecha,
              actor: actor, request_key: "#{request_key}:wac:#{source.id}", lote_ids: ids_lote.to_a,
              sufijo_neutro_reversa_ids: neutral_ids).movimiento
            neutral_ids << reversal.id
            wac_cubierto_revertido[fila.id] = reversal
          end
        end

        # The preflight already rejected unrelated/interleaved activity. Repeat
        # this assertion after writes to defend against any non-cooperating writer.
        raise Error, "El lote WAC del artículo #{articulo_id} no quedó compensado de forma completa." unless
          neutral_ids.length == sources.length
      end
      wac_cubierto_revertido
    end

    def persistir_reversas_asignacion!(nota:, actor:, fecha:, request_key:, asignaciones:, fisicos:, wac:)
      asignaciones.each do |fila|
        movimiento_fisico = fisicos[fila.id]
        movimiento_wac = wac[fila.movimiento_wac_id] if fila.movimiento_wac_id
        fingerprint = Inventario::Ledger.fingerprint(nota_id: nota.id, asignacion_id: fila.id,
          fecha_efectiva: fecha, actor_id: actor.id, movimiento_fisico_id: movimiento_fisico&.id,
          movimiento_wac_id: movimiento_wac&.id, segmento: fila.segmento)
        key = "#{request_key}:allocation:#{fila.id}"
        existente = AsignacionFaltanteNotaCredito.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave de la asignación ya fue usada con otro contenido.' unless existente.request_fingerprint == fingerprint
          raise Error, 'La reversa idempotente existente no coincide con la fila original.' unless
            existente.tipo == 'reversa' && existente.reversa_de_id == fila.id && existente.estado == 'sellada'
          next
        end
        AsignacionFaltanteNotaCredito.create!(
          nota: nota, detalle_factura_nota: fila.detalle_factura_nota,
          faltante_inventario_valorizado: fila.faltante_inventario_valorizado,
          asignacion_regularizacion_faltante: nil, reversa_de: fila,
          movimiento_fisico: movimiento_fisico, movimiento_wac: movimiento_wac,
          cuenta_contable_inventario: fila.cuenta_contable_inventario,
          cuenta_contable_costo_ventas: fila.cuenta_contable_costo_ventas,
          user: actor, fecha_efectiva: fecha, tipo: 'reversa', segmento: fila.segmento,
          cantidad_base: fila.cantidad_base, valor_wac_snapshot: fila.valor_wac_snapshot,
          valor_funcional_cogs_snapshot: fila.valor_funcional_cogs_snapshot,
          contabilidad_habilitada_snapshot: fila.contabilidad_habilitada_snapshot,
          estado: 'sellada', request_key: key, request_fingerprint: fingerprint
        )
      end
    end

  end
end
