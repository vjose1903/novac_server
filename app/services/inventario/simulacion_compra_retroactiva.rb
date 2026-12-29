require 'bigdecimal'
require 'date'

module Inventario
  # Proyección informativa: nunca registra movimientos ni asientos. El escenario
  # inserta una entrada después de todos los movimientos de su fecha efectiva.
  class SimulacionCompraRetroactiva
    class Error < StandardError; end
    MAX_MOVIMIENTOS = 5_000
    CERO = BigDecimal('0')

    def evaluar!(articulo_id: nil, fecha_efectiva: nil, cantidad_base: nil, costo_unitario_funcional: nil)
      fecha = Date.iso8601(fecha_efectiva.to_s)
      cantidad = decimal!(cantidad_base, 12, 'cantidad', 18)
      costo = decimal!(costo_unitario_funcional, 27, 'costo', 14)
      raise Error, 'Cantidad y costo deben ser positivos.' unless cantidad.positive? && costo.positive?

      MovimientoInventarioValorizado.transaction do
        # Los escritores del ledger usan este mismo lock antes de cambiar saldos.
        Inventario::Ledger.lock!
        articulo = Articulo.find_by(id: articulo_id)
        raise Error, 'El artículo no existe.' unless articulo
        saldo = SaldoInventarioValorizado.find_by(articulo_id: articulo.id)
        raise Error, 'El artículo no tiene saldo valorizado verificable.' unless saldo
        movimientos = MovimientoInventarioValorizado.where(articulo_id: articulo.id)
          .order(:fecha_efectiva, :id).limit(MAX_MOVIMIENTOS + 1).to_a
        raise Error, 'El historial excede el límite de simulación.' if movimientos.size > MAX_MOVIMIENTOS
        raise Error, 'Se requiere una apertura histórica anterior o igual a la fecha propuesta.' unless
          movimientos.first&.tipo == 'apertura' && movimientos.first.fecha_efectiva <= fecha
        raise Error, 'No hay movimientos posteriores a la fecha propuesta; no es una compra retroactiva.' unless
          movimientos.last.fecha_efectiva > fecha
        raise Error, 'El artículo tiene faltantes históricos; requiere un simulador de regularizaciones.' if
          FaltanteInventarioValorizado.where(articulo_id: articulo.id).exists?

        original = { cantidad: CERO, valor: CERO }
        escenario = { cantidad: CERO, valor: CERO }
        tramos = []
        insertada = false
        valor_compra = redondear(cantidad * costo, 8)
        raise Error, 'La compra no produce un valor representable.' unless valor_compra.positive?
        movimientos.each do |mov|
          if !insertada && mov.fecha_efectiva > fecha
            sumar_compra!(escenario, cantidad, valor_compra)
            insertada = true
          end
          validar_movimiento!(mov)
          valor_original = aplicar!(original, mov, verificar: true)
          valor_escenario = aplicar!(escenario, mov, verificar: false)
          if insertada
            tramos << { movimiento_id: mov.id, fecha: mov.fecha_efectiva, tipo: mov.tipo,
              direccion: mov.direccion, cantidad_base: cadena(mov.cantidad_base),
              valor_original: cadena(valor_original), valor_simulado: cadena(valor_escenario),
              diferencia: cadena(valor_escenario - valor_original) }
          end
        end
        sumar_compra!(escenario, cantidad, valor_compra) unless insertada
        unless original[:cantidad] == saldo.cantidad_base.to_d && original[:valor] == saldo.valor_funcional.to_d &&
            promedio(original) == saldo.costo_promedio_funcional.to_d
          raise Error, 'El historial reconstruido no coincide con el saldo WAC actual; no se puede certificar la simulación.'
        end

        { articulo_id: articulo.id, fecha_efectiva: fecha, posicion_insercion: 'fin_del_dia',
          cantidad_base: cadena(cantidad), costo_unitario_funcional: cadena(costo), valor_compra: cadena(valor_compra),
          saldo_original: serializar(original), saldo_simulado: serializar(escenario), tramos: tramos,
          diferencia_inventario: cadena(escenario[:valor] - original[:valor]),
          huella_historia: Inventario::Ledger.fingerprint(movimientos.map { |m|
            [m.id, m.fecha_efectiva, m.tipo, m.direccion, m.cantidad_base, m.costo_unitario_funcional,
              m.valor_funcional, m.origen_type, m.origen_id, m.origen_detalle_type, m.origen_detalle_id, m.request_fingerprint]
          }),
          contabilizacion_habilitada: false, alcance: 'Solo valoración WAC; no calcula asientos ni modifica documentos.' }
      end
    rescue Date::Error, ArgumentError, TypeError
      raise Error, 'Fecha o valores de simulación inválidos.'
    end

    private

    def validar_movimiento!(mov)
      valido = mov.cantidad_base.to_d >= 0 && mov.costo_unitario_funcional.to_d >= 0 &&
        !mov.reversa_de_id && !mov.movimiento_venta_origen_id &&
        !mov.reversion_asignacion_regularizacion_faltante_id && !mov.asignacion_faltante_nota_credito_id &&
        ((%w[apertura compra].include?(mov.tipo) && mov.direccion == 'entrada') || (mov.tipo == 'venta' && mov.direccion == 'salida'))
      raise Error, "El movimiento ##{mov.id} (#{mov.tipo}) requiere un simulador de cadena específico." unless valido
    end

    def aplicar!(saldo, mov, verificar:)
      cantidad = mov.cantidad_base.to_d
      valor = if mov.direccion == 'entrada'
        redondear(cantidad * mov.costo_unitario_funcional.to_d, 8)
      else
        raise Error, "El movimiento ##{mov.id} excede el saldo reconstruido." unless cantidad.positive? && cantidad <= saldo[:cantidad]
        cantidad == saldo[:cantidad] ? saldo[:valor] : redondear(cantidad * promedio(saldo), 8)
      end
      if verificar && valor != mov.valor_funcional.to_d
        raise Error, "El valor histórico del movimiento ##{mov.id} no coincide con el WAC reconstruido."
      end
      if mov.direccion == 'entrada'
        sumar_compra!(saldo, cantidad, valor)
      else
        saldo[:cantidad] -= cantidad
        saldo[:valor] -= valor
      end
      valor
    end

    def sumar_compra!(saldo, cantidad, valor)
      saldo[:cantidad] += cantidad
      saldo[:valor] += valor
    end

    def promedio(saldo)
      saldo[:cantidad].zero? ? CERO : redondear(saldo[:valor] / saldo[:cantidad], 12)
    end

    def serializar(saldo)
      { cantidad_base: cadena(saldo[:cantidad]), valor_funcional: cadena(saldo[:valor]), costo_promedio: cadena(promedio(saldo)) }
    end

    def redondear(valor, precision) = valor.round(precision, BigDecimal::ROUND_HALF_UP)
    def cadena(valor) = valor.to_d.to_s('F')

    def decimal!(valor, escala, nombre, enteros)
      numero = BigDecimal(valor.to_s)
      raise Error, "El #{nombre} excede la precisión permitida." unless numero.finite? && numero == numero.round(escala) && numero.abs < BigDecimal("1e#{enteros}")
      numero
    end
  end
end
