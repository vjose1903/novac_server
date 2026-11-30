require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class TransferenciaProduccion
      EVENTO_KEY = 'transferencia_inventario_produccion'.freeze
      EVENTO_REVERSA_KEY = 'transferencia_inventario_produccion_reversion'.freeze
      DECIMALES_ASIENTO = 6
      UNIDAD_REDONDEO_ASIENTO = BigDecimal('0.000001')

      def procesar!(produccion:, movimientos_por_detalle:, actor:)
        return nil unless system_has_contabilidad == true
        raise ReglaIncompletaError, ['La producción requiere usuario autenticado.'] unless actor&.persisted?

        detalles_productos = produccion.detalles_produccion.includes(:articulo, ingredientes_produccion: :articulo).to_a
        detalles_ingredientes = detalles_productos.flat_map { |detalle| detalle.ingredientes_produccion.to_a }
        detalles = detalles_productos + detalles_ingredientes
        raise ReglaIncompletaError, ['La producción no conserva sus detalles e ingredientes.'] if detalles_productos.empty? || detalles_ingredientes.empty?

        importes_por_detalle = {}
        detalles_productos.each do |detalle|
          movimientos = movimientos_por_detalle["DetalleProduccion:#{detalle.id}"] || {}
          movimiento = movimientos[:producto_terminado] || movimientos['producto_terminado']
          validar_movimiento!(movimiento, produccion, detalle, direccion: 'entrada')
          ingredientes = detalle.ingredientes_produccion.to_a.sort_by(&:id)
          componentes = ingredientes.map do |ingrediente|
            filas = movimientos[:ingredientes] || movimientos['ingredientes'] || []
            fila = Array(filas).find { |item| item.origen_detalle_id == ingrediente.id }
            validar_movimiento!(fila, produccion, ingrediente, direccion: 'salida')
            [ingrediente, fila]
          end
          montos_credito = distribuir_redondeo_asiento!(movimiento, componentes)
          importes_por_detalle["DetalleProduccion:#{detalle.id}"] = {
            wac_producto_terminado: normalizar_monto_asiento(movimiento.valor_funcional),
            wac_ingrediente: BigDecimal('0')
          }
          componentes.each_with_index do |(ingrediente, _fila), index|
            importes_por_detalle["DetalleProduccionIngrediente:#{ingrediente.id}"] = {
              wac_producto_terminado: BigDecimal('0'),
              wac_ingrediente: montos_credito[index]
            }
          end
        end

        fecha = produccion.fecha_equivalente.to_date
        plantillas = PlantillaAsientoAutomatico.vigente(EVENTO_KEY, fecha).limit(2).to_a
        raise ReglaIncompletaError, ['No hay una plantilla publicada y vigente para transferencia de inventario por producción. Configure y publique transferencia_inventario_produccion.'] if plantillas.empty?
        raise ReglaIncompletaError, ['Hay más de una versión publicada y vigente para la transferencia de producción.'] if plantillas.length > 1
        validar_plantilla!(plantillas.first)

        propuesta = Generador.new.proponer(
          plantilla: plantillas.first,
          fecha: fecha,
          evento_key: EVENTO_KEY,
          origen_type: 'Produccion',
          origen_id: produccion.id,
          revision: 1,
          importes: {},
          importes_por_detalle: importes_por_detalle,
          contexto: { detalles: detalles },
          conversion_factor: BigDecimal('1')
        )
        Persistidor.new.procesar(
          propuesta: propuesta,
          usuario_creador_id: actor.id,
          comentario: "Transferencia de inventario por producción ##{produccion.numero}"
        )
      rescue PeriodoFiscal::PeriodoCerradoError, ErrorPersistencia, ActiveRecord::RecordInvalid => error
        mensaje = error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message
        raise ReglaIncompletaError, [mensaje]
      end

      def revertir!(reversion:, actor:)
        raise ReglaIncompletaError, ['La reversa de producción requiere un usuario autenticado.'] unless actor&.persisted?
        eventos = ContabilizacionAutomatica.where(
          evento_key: EVENTO_KEY, origen_type: 'Produccion', origen_id: reversion.produccion_id,
          revision: 1, estado: 'procesada'
        ).order(:id).lock.to_a
        raise ReglaIncompletaError, ['No existe un asiento de transferencia procesado para esta producción.'] unless eventos.length == 1
        raise ReglaIncompletaError, ['La reversa contable de esta producción ya existe.'] if ContabilizacionAutomatica.exists?(
          evento_key: EVENTO_REVERSA_KEY, origen_type: 'ReversionProduccion', origen_id: reversion.id, revision: 1
        )

        evento = eventos.first
        asiento_original = evento.cabeza_asiento_contable
        unless evento.procesada_historicamente? && asiento_original&.persisted? && asiento_original.estado && asiento_original.is_validated
          raise ReglaIncompletaError, ['El asiento histórico de producción no está activo y validado; no se puede revertir con seguridad.']
        end
        originales = asiento_original.detalles_asientos_contables.order(:id).to_a
        raise ReglaIncompletaError, ['El asiento histórico no tiene líneas para compensar.'] if originales.empty?

        lineas = originales.map.with_index do |original, index|
          cuenta = CuentaContable.find_by(id: original.cuenta_contable_auxiliar_id, estado: true, is_control: false)
          control = cuenta && CuentaContable.find_by(id: cuenta.cuenta_control_id, estado: true, is_control: true)
          raise ReglaIncompletaError, ['No se encuentra activa una de las cuentas históricas de producción; la reversa contable queda bloqueada.'] unless cuenta && control
          {
            orden: index + 1,
            concepto: "Reversa transferencia producción: #{original.concepto}"[0, 255],
            cuenta_contable_auxiliar_id: cuenta.id,
            cuenta_contable_control_id: control.id,
            valor_debito: original.valor_credito,
            valor_credito: original.valor_debito,
            cuenta_comun: original.cuenta_comun,
            rol_contable: original.rol_contable,
            tercero_type: original.tercero_type,
            tercero_id: original.tercero_id,
            origen_type: 'ReversionProduccion',
            origen_id: reversion.id,
            origen_detalle_type: original.origen_detalle_type,
            origen_detalle_id: original.origen_detalle_id,
            entidad_type: original.entidad_type,
            entidad_id: original.entidad_id
          }
        end
        identidad = { evento_key: EVENTO_REVERSA_KEY, origen_type: 'ReversionProduccion', origen_id: reversion.id, revision: 1 }
        propuesta = identidad.merge(
          plantilla_key: evento.plantilla_key,
          plantilla_version: evento.plantilla_version,
          fecha: reversion.fecha_efectiva,
          total_debito: lineas.sum { |linea| BigDecimal((linea[:valor_debito] || 0).to_s) },
          total_credito: lineas.sum { |linea| BigDecimal((linea[:valor_credito] || 0).to_s) },
          lineas: lineas
        )
        propuesta[:idempotency_key] = IdentidadEvento.clave(**identidad)
        propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        Persistidor.new.procesar(
          propuesta: propuesta,
          usuario_creador_id: actor.id,
          comentario: "Reversa transferencia de producción ##{reversion.produccion_id}: #{reversion.motivo}"[0, 255]
        )
      rescue PeriodoFiscal::PeriodoCerradoError, ErrorPersistencia, ActiveRecord::RecordInvalid => error
        mensaje = error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message
        raise ReglaIncompletaError, [mensaje]
      end

      private

      def validar_movimiento!(movimiento, produccion, detalle, direccion:)
        valido = movimiento&.persisted? && movimiento.origen_type == Produccion.name && movimiento.origen_id == produccion.id &&
          movimiento.origen_detalle_type == detalle.class.name && movimiento.origen_detalle_id == detalle.id &&
          movimiento.articulo_id == detalle.articulo_id && movimiento.tipo == 'transferencia_produccion' &&
          movimiento.direccion == direccion && movimiento.valor_funcional.to_d.positive?
        raise ReglaIncompletaError, ['No se pudo demostrar el origen WAC de cada producto e ingrediente de producción.'] unless valido
      end

      def distribuir_redondeo_asiento!(movimiento_terminado, componentes)
        raise ReglaIncompletaError, ['El producto terminado no tiene importe WAC suficiente para contabilizar a seis decimales.'] if
          normalizar_monto_asiento(movimiento_terminado.valor_funcional).zero?
        raise ReglaIncompletaError, ['La producción no tiene componentes WAC para distribuir el importe del asiento.'] if componentes.empty?

        total_debito = normalizar_monto_asiento(movimiento_terminado.valor_funcional)
        montos = componentes.map { |_detalle, fila| normalizar_monto_asiento(fila.valor_funcional) }
        residuo = total_debito - montos.sum(BigDecimal('0'))
        tolerancia = UNIDAD_REDONDEO_ASIENTO * BigDecimal((componentes.length + 1).to_s) / 2
        if residuo.abs > tolerancia
          raise ReglaIncompletaError, ['La diferencia WAC de la producción supera la tolerancia de redondeo del asiento; no se puede contabilizar automáticamente.']
        end

        indice_residuo = (montos.length - 1).downto(0).find { |indice| montos[indice] + residuo >= 0 }
        raise ReglaIncompletaError, ['No hay una línea de ingrediente que pueda absorber el residuo de redondeo sin generar un crédito negativo.'] unless indice_residuo
        montos[indice_residuo] += residuo
        if montos.any?(&:negative?)
          raise ReglaIncompletaError, ['La distribución del redondeo produciría un crédito negativo para un ingrediente.']
        end
        montos
      end

      def normalizar_monto_asiento(valor)
        BigDecimal(valor.to_s).round(DECIMALES_ASIENTO, BigDecimal::ROUND_HALF_UP)
      end

      def validar_plantilla!(plantilla)
        plantilla.validar_completa!
        roles = plantilla.lineas_plantillas_asientos_automaticos.map do |linea|
          [linea.rol_contable_semantico(EVENTO_KEY), linea.lado]
        end
        esperado = [['inventario_terminado', 'debito'], ['inventario_ingrediente', 'credito']]
        raise ReglaIncompletaError, ['La plantilla de producción debe debitar inventario de producto terminado y acreditar inventario de ingredientes por su valor WAC.'] unless roles.sort == esperado.sort
      end
    end
  end
end
