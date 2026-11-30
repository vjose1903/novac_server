require 'bigdecimal'

module Inventario
  class SalidaConduceValorizada
    class Error < StandardError; end

    def registrar!(conduce:, detalle:, movimiento_fisico:, actor:)
      raise Error, 'La salida WAC de conduce requiere una transacción abierta para confirmar juntos existencia, WAC y asiento.' unless ActiveRecord::Base.connection.transaction_open?

      Ledger.lock!
      validar_identidad!(conduce, detalle, movimiento_fisico, actor)
      return nil unless MovimientoFisico.inventariable?(detalle.articulo)

      fecha = fecha!(conduce.fecha_equivalente)
      cantidad = decimal!(detalle.cantidad_en_unidades, 'cantidad despachada')
      existente = MovimientoInventarioValorizado.where(
        origen_type: 'CabeceraConduce', origen_id: conduce.id,
        origen_detalle_type: 'DetalleConduce', origen_detalle_id: detalle.id,
        articulo_id: detalle.articulo_id, tipo: 'venta', direccion: 'salida'
      ).order(:id).lock.to_a
      raise Error, 'El despacho tiene más de una salida WAC; requiere revisión.' if existente.length > 1

      movimiento_wac = if existente.one?
        row = existente.first
        unless row.cantidad_base.to_d == cantidad && row.fecha_efectiva == fecha && row.reversa_de_id.nil? && !row.reverso
          raise Error, 'La salida WAC existente no coincide con este despacho.'
        end
        row
      else
        LedgerValorizado.registrar!(
          articulo: detalle.articulo,
          origen: conduce,
          origen_detalle: detalle,
          direccion: 'salida',
          tipo: 'venta',
          fecha_efectiva: fecha,
          cantidad_base: cantidad,
          actor: actor,
          request_key: "conduce-valor:#{conduce.id}:#{detalle.id}"
        ).movimiento
      end

      return movimiento_wac if detalle.contabilidad_habilitada_snapshot == false

      servicio_costo = if detalle.detalle_factura_id.nil? && detalle.cogs_conduce_independiente_snapshot == 'al_facturar'
        Contabilidad::AsientosAutomaticos::CostoConduceDiferido.new
      else
        Contabilidad::AsientosAutomaticos::CostoConduce.new
      end
      servicio_costo.procesar!(
        conduce: conduce, detalle: detalle, movimiento_wac: movimiento_wac, actor: actor
      )
      movimiento_wac
    rescue LedgerValorizado::Error, Ledger::Error, PeriodoFiscal::PeriodoCerradoError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError => error
      raise Error, error.message
    end

    private

    def validar_identidad!(conduce, detalle, movimiento_fisico, actor)
      factura = detalle&.detalle_factura&.cabecera_factura
      identidad_base = conduce&.persisted? && conduce.estado? && detalle&.persisted? && detalle.cabecera_conduce_id == conduce.id &&
        movimiento_fisico&.persisted? && actor&.persisted?
      independiente = identidad_base && detalle.detalle_factura_id.nil? &&
        %w[al_conducir al_facturar].include?(detalle.cogs_conduce_independiente_snapshot) &&
        detalle.evento_salida_factura_adelantada.blank?
      if independiente && detalle.cogs_conduce_independiente_snapshot == 'al_facturar' &&
          !ConfiguracionInventarioCosteo::AL_FACTURAR_CONDUCE_INDEPENDIENTE_HABILITADO
        raise Error, 'La política al_facturar para conduces independientes sigue bloqueada hasta integrar factura, notas de crédito y sus reversas.'
      end
      adelantada = identidad_base &&
        detalle.evento_salida_factura_adelantada == 'al_conducir' && detalle.detalle_factura&.persisted? &&
        detalle.articulo_id == detalle.detalle_factura.articulo_id && factura&.persisted? && factura.estado? &&
        factura.is_adelantada? && factura.tipo.to_s.downcase == 'venta' &&
        factura.evento_salida_factura_adelantada == 'al_conducir'
      raise Error, 'El despacho debe tener una política histórica al_conducir compatible con su origen.' unless independiente || adelantada
      if detalle.contabilidad_habilitada_snapshot.nil?
        raise Error, 'El detalle del conduce no conserva el snapshot de contabilidad; no se puede confirmar una salida valorizada verificable.'
      end

      coincide = movimiento_fisico.origen_type == 'CabeceraConduce' && movimiento_fisico.origen_id == conduce.id &&
        movimiento_fisico.origen_detalle_type == 'DetalleConduce' && movimiento_fisico.origen_detalle_id == detalle.id &&
        movimiento_fisico.articulo_id == detalle.articulo_id &&
        movimiento_fisico.evento == (independiente ? 'conduce_salida' : 'al_conducir') &&
        OperadoresMovimiento.return_operador(movimiento_fisico.accion) == '-' &&
        movimiento_fisico.cantidad_en_unidades.to_d == detalle.cantidad_en_unidades.to_d &&
        movimiento_fisico.reversa_de_id.nil? && !movimiento_fisico.reversa
      raise Error, 'El movimiento físico no coincide exactamente con el detalle del conduce.' unless coincide

      fuentes = MovimientosInventario.where(
        origen_type: 'CabeceraConduce', origen_id: conduce.id, origen_detalle_type: 'DetalleConduce',
        origen_detalle_id: detalle.id, articulo_id: detalle.articulo_id
      ).to_a
      raise Error, 'El detalle del conduce debe conservar una única salida física exacta y activa.' unless fuentes.one? && fuentes.first.id == movimiento_fisico.id
      PeriodoFiscal.with_open_period_for!(fecha!(conduce.fecha_equivalente))
    end

    def decimal!(value, label)
      amount = BigDecimal(value.to_s)
      raise Error, "La #{label} debe ser finita y mayor que cero." unless amount.finite? && amount.positive?

      amount
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, "La #{label} no es válida."
    end

    def fecha!(value)
      value.respond_to?(:to_date) ? value.to_date : Date.iso8601(value.to_s)
    rescue ArgumentError, TypeError, Date::Error
      raise Error, 'La fecha del conduce no es válida para valorizar la salida.'
    end
  end
end
