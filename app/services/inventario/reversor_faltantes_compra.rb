module Inventario
  # Compensates only the exact, contiguous receipt/regularization suffix. The
  # caller must keep the purchase, its GL reversal and these writes atomic.
  class ReversorFaltantesCompra
    class Error < StandardError; end

    CONTEXTO = :reversa_regularizacion_faltante_compra_interna

    def revertir!(factura:, fecha:, actor:, request_key:)
      contexto_previo = Thread.current[CONTEXTO]
      raise Error, 'La reversa de faltantes no está habilitada.' unless PoliticaFaltantes::HABILITADA
      raise Error, 'La reversa requiere una transacción y un usuario autenticado.' unless
        ActiveRecord::Base.connection.transaction_open? && actor&.persisted?

      Ledger.lock!
      PeriodoFiscal.with_open_period_for!(fecha)
      fuentes = ::FuenteAsientoInventarioCompra.where(cabecera_factura_id: factura.id).order(:id).lock.to_a
      originales = AsignacionRegularizacionFaltante.where(fuente_asiento_inventario_compra_id: fuentes.map(&:id),
        tipo: 'regularizacion').includes(:reversa, :reversiones_parciales, :movimiento_wac, :movimiento_fisico,
          :contabilizacion_automatica, :cabeza_asiento_contable).order(:id).lock.to_a
      raise Error, 'La compra tiene regularizaciones ya reversadas.' if originales.any? { |fila| fila.reversa.present? }
      return [] if originales.empty?

      compensaciones = originales.to_h do |fila|
        pares = fila.reversiones_parciales.includes(:asignacion_faltante_nota_credito).order(:id).to_a
        unless pares.all? do |reversion|
          asignacion = reversion.asignacion_faltante_nota_credito
          AnuladorNotaConFaltantes.new.verificar_receipt_historica!(nota: asignacion.nota)
          ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(asignacion) == 0 &&
            reversion.exacta_para_asignacion_nc?(asignacion) && reversion.fecha_efectiva.to_date <= fecha
        end
          raise Error, 'La compra tiene devoluciones activas o compensaciones sin evidencia exacta.'
        end
        [fila.id, pares]
      end

      fuentes_por_wac = fuentes.index_by(&:movimiento_inventario_valorizado_id)
      originales.group_by { |fila| fila.movimiento_wac.articulo_id }.each do |articulo_id, filas|
        compras = filas.map(&:movimiento_compra_valorizado_id).uniq
        regularizaciones = filas.map(&:movimiento_wac_id)
        pares = filas.flat_map { |fila| compensaciones.fetch(fila.id) }
        neutrales_wac = pares.flat_map { |r| [r.asignacion_faltante_nota_credito.movimiento_wac_id, r.movimiento_wac_id] }
        permitidos = compras + regularizaciones + neutrales_wac
        sufijo = MovimientoInventarioValorizado.where(articulo_id: articulo_id).where('id >= ?', permitidos.min)
          .order(:id).lock.to_a
        unless sufijo.map(&:id).sort == permitidos.sort && filas.all? { |fila| fila.valid? && fila.fecha_efectiva.to_date <= fecha }
          raise Error, 'Existen movimientos WAC posteriores o regularizaciones sin evidencia exacta; no se puede revertir la compra.'
        end
        fisicos = filas.map(&:movimiento_fisico_id) + pares.flat_map { |r| [r.asignacion_faltante_nota_credito.movimiento_fisico_id, r.movimiento_fisico_id] } + fuentes.select { |f| compras.include?(f.movimiento_inventario_valorizado_id) }
          .map do |f|
            candidatos = MovimientosInventario.where(origen_type: 'CabeceraFactura', origen_id: factura.id,
              origen_detalle_type: 'DetalleFactura', origen_detalle_id: f.detalle_factura_id,
              evento: 'factura_entrada', reversa_de_id: nil).pluck(:id)
            raise Error, 'La recepción no conserva una entrada física única.' unless candidatos.one?
            candidatos.first
          end
        primero = MovimientosInventario.where(id: fisicos).order(:fecha_efectiva, :id).first
        posteriores = MovimientosInventario.where(articulo_id: articulo_id)
          .where('fecha_efectiva > :fecha OR (fecha_efectiva = :fecha AND id >= :id)', fecha: primero.fecha_efectiva, id: primero.id)
          .pluck(:id)
        raise Error, 'Existen movimientos físicos posteriores ajenos a la compra y sus regularizaciones.' unless posteriores.sort == fisicos.sort
      end

      Thread.current[CONTEXTO] = true
      originales.sort_by { |fila| fila.movimiento_wac_id }.reverse.map do |fila|
        revertir_tramo!(fila, fuentes_por_wac.fetch(fila.movimiento_compra_valorizado_id), fecha, actor, request_key, originales,
          compensaciones.values.flatten.select { |r| r.movimiento_wac.articulo_id == fila.movimiento_wac.articulo_id }.map(&:movimiento_wac_id))
      end
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error, UltimoCosto::Error, ActiveRecord::RecordInvalid => error
      raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message
    ensure
      Thread.current[CONTEXTO] = contexto_previo
    end

    private

    def revertir_tramo!(fila, fuente, fecha, actor, key, lote, neutrales_wac)
      original = fila.movimiento_wac
      wac = LedgerValorizado.revertir!(movimiento: original, fecha_efectiva: fecha, actor: actor,
        request_key: "#{key}:faltante:#{fila.id}:wac", lote_ids: lote.flat_map { |f| [f.movimiento_wac_id, f.movimiento_compra_valorizado_id] },
        sufijo_neutro_reversa_ids: neutrales_wac).movimiento
      fisico = fila.movimiento_fisico
      respuesta = MovimientoFisico.aplicar(
        movimiento: { 'articulo_id' => fisico.articulo_id, 'cantidad' => fisico.cantidad,
          'cantidad_en_unidades' => fisico.cantidad_en_unidades, 'medida' => fisico.medida,
          'motivo' => "Reversa de regularización ##{fila.id}" }, operador: '+',
        fecha_movimiento: fecha, accion: 'movimiento', padre: nil, origen: fuente.cabecera_factura,
        detalle_origen: fuente.detalle_factura, actor: actor, reversa_de: fisico,
        evento: 'regularizacion_faltante_reversa', request_key: "#{key}:faltante:#{fila.id}:fisico",
        request_fingerprint: Ledger.fingerprint(original: fisico.id, fecha: fecha, actor: actor.id))
      raise Error, respuesta.get_msgs.to_a.join(' ').presence || 'No se pudo revertir la salida física.' unless respuesta.status_valid

      evento = fila.contabilizacion_automatica
      asiento = fila.cabeza_asiento_contable
      raise Error, 'El posting original de regularización no es verificable.' unless evento&.procesada_historicamente? &&
        asiento&.estado && asiento.is_validated && fila.send(:posting_contable_propio_verificado?)
      lineas = asiento.detalles_asientos_contables.order(:id).map.with_index do |linea, index|
        { orden: index + 1, concepto: "Reversa #{linea.rol_contable}",
          cuenta_contable_auxiliar_id: linea.cuenta_contable_auxiliar_id, cuenta_contable_control_id: linea.cuenta_contable_control_id,
          valor_debito: linea.valor_credito, valor_credito: linea.valor_debito, cuenta_comun: linea.cuenta_comun,
          rol_contable: linea.rol_contable, tercero_type: linea.tercero_type, tercero_id: linea.tercero_id,
          entidad_type: linea.entidad_type, entidad_id: linea.entidad_id, origen_type: 'MovimientoInventarioValorizado', origen_id: wac.id }
      end
      identidad = { evento_key: AsignacionRegularizacionFaltante::EVENTO_REVERSA_KEY,
        origen_type: 'MovimientoInventarioValorizado', origen_id: wac.id, revision: 1 }
      propuesta = identidad.merge(plantilla_key: evento.plantilla_key, plantilla_version: evento.plantilla_version,
        fecha: fecha, lineas: lineas, total_debito: lineas.sum { |l| l[:valor_debito].to_d },
        total_credito: lineas.sum { |l| l[:valor_credito].to_d })
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      asiento_reverso = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta,
        usuario_creador_id: actor.id, comentario: "Reversa de regularización ##{fila.id}")
      posting = ContabilizacionAutomatica.find_by!(cabeza_asiento_contable_id: asiento_reverso.id)
      reversa = AsignacionRegularizacionFaltante.create!(faltante_inventario_valorizado: fila.faltante_inventario_valorizado,
        movimiento_compra_valorizado: fila.movimiento_compra_valorizado, fuente_asiento_inventario_compra: fuente,
        movimiento_fisico: respuesta.get_data, movimiento_wac: wac, reversa_de: fila, user: actor,
        cuenta_contable_inventario_id: fila.cuenta_contable_inventario_id,
        cuenta_contable_costo_ventas_id: fila.cuenta_contable_costo_ventas_id,
        contabilizacion_automatica: posting, cabeza_asiento_contable: asiento_reverso,
        fecha_efectiva: fecha, tipo: 'reversa', cantidad_base: fila.cantidad_base,
        costo_unitario_funcional_snapshot: fila.costo_unitario_funcional_snapshot,
        valor_wac_snapshot: fila.valor_wac_snapshot, valor_funcional_contable_snapshot: fila.valor_funcional_contable_snapshot,
        contabilidad_habilitada_snapshot: true, request_key: "#{key}:faltante:#{fila.id}:reversa",
        request_fingerprint: Ledger.fingerprint(original: fila.id, fecha: fecha, actor: actor.id))
      if fila.faltante_inventario_valorizado.politica_snapshot == 'permitir_con_ultimo_costo'
        evidencia = EvidenciaUltimoCosto.find_by!(asignacion_regularizacion_faltante_id: fila.id, tipo: 'regularizacion')
        UltimoCosto.revertir!(evidencia: evidencia, actor: actor, fecha: fecha, origen: reversa)
      end
      reversa
    end
  end
end
