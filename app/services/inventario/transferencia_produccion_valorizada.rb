require 'bigdecimal'

module Inventario
  class TransferenciaProduccionValorizada
    class Error < StandardError; end

    def registrar!(detalle:, actor:)
      produccion = detalle&.produccion
      validar_identidad!(produccion, detalle, actor)
      fecha = produccion.fecha_equivalente
      raise Error, 'La producción no tiene una fecha efectiva verificable.' if fecha.blank?

      total_componentes = BigDecimal('0')
      movimientos_ingredientes = detalle.ingredientes_produccion.includes(:articulo).order(:id).map do |ingrediente|
        movimiento = LedgerValorizado.registrar!(
          articulo: ingrediente.articulo,
          origen: produccion,
          origen_detalle: ingrediente,
          direccion: 'salida',
          tipo: 'transferencia_produccion',
          fecha_efectiva: fecha,
          cantidad_base: ingrediente.cantidad_en_unidades,
          actor: actor,
          request_key: "produccion:#{produccion.id}:detalle:#{detalle.id}:ingrediente:#{ingrediente.id}"
        ).movimiento
        desperdicio = (ingrediente.cantidad_desperdicio || 0).to_d
        valor_desperdicio = if desperdicio == movimiento.cantidad_base.to_d
          movimiento.valor_funcional.to_d
        else
          (movimiento.valor_funcional.to_d * desperdicio / movimiento.cantidad_base.to_d).round(8, BigDecimal::ROUND_HALF_UP)
        end
        ingrediente.registrar_valor_desperdicio!(valor_desperdicio) unless ingrediente.cantidad_desperdicio.nil?
        total_componentes += movimiento.valor_funcional.to_d
        movimiento
      end
      raise Error, 'La producción no conserva ingredientes valorizables.' if movimientos_ingredientes.empty? || !total_componentes.positive?

      desperdicio = detalle.ingredientes_produccion.sum { |i| (i.valor_desperdicio_funcional || 0).to_d }
      costo_conversion = (detalle.costo_conversion_funcional || 0).to_d
      total_terminado = total_componentes + costo_conversion
      total_terminado -= desperdicio if detalle.tratamiento_desperdicio == 'gasto'
      raise Error, 'El producto terminado debe conservar un costo valorizable positivo.' unless total_terminado.positive?

      cantidad_terminada = BigDecimal(detalle.cantidad_en_unidades.to_s)
      costo_unitario = (total_terminado / cantidad_terminada).round(LedgerValorizado::DECIMALES_COSTO_MOVIMIENTO, BigDecimal::ROUND_HALF_UP)
      movimiento_terminado = LedgerValorizado.registrar!(
        articulo: detalle.articulo,
        origen: produccion,
        origen_detalle: detalle,
        direccion: 'entrada',
        tipo: 'transferencia_produccion',
        fecha_efectiva: fecha,
        cantidad_base: cantidad_terminada,
        costo_unitario_funcional: costo_unitario,
        valor_funcional_snapshot: Inventario::CapacidadesProduccion.habilitada? ? total_terminado : nil,
        actor: actor,
        request_key: "produccion:#{produccion.id}:detalle:#{detalle.id}:terminado"
      ).movimiento

      { producto_terminado: movimiento_terminado, ingredientes: movimientos_ingredientes }
    rescue LedgerValorizado::Error, PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    end

    private

    def validar_identidad!(produccion, detalle, actor)
      valido = produccion&.persisted? && detalle&.persisted? && detalle.produccion_id == produccion.id &&
        detalle.articulo&.persisted? && detalle.cantidad_en_unidades.to_d.positive? && actor&.persisted? &&
        detalle.ingredientes_produccion.exists?
      raise Error, 'La transferencia WAC requiere una producción, producto terminado, ingredientes y usuario persistidos.' unless valido
      PeriodoFiscal.with_open_period_for!(produccion.fecha_equivalente.to_date)
      articulos = [detalle.articulo, *detalle.ingredientes_produccion.includes(:articulo).map(&:articulo)].uniq(&:id)
      articulos.each { |articulo| validar_paridad_fisica_wac!(articulo) }
    end

    def validar_paridad_fisica_wac!(articulo)
      saldo = SaldoInventarioValorizado.find_by(articulo_id: articulo.id)
      raise Error, "El artículo #{articulo.nombre} no tiene saldo WAC inicial aprobado." unless saldo
      unless saldo.cantidad_base.to_d == articulo.existencia.to_d
        raise Error, "La existencia física y el saldo WAC de #{articulo.nombre} no coinciden; concilie el inventario antes de producir."
      end
    end
  end
end
