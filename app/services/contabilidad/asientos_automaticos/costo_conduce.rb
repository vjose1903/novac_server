require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class CostoConduce
      EVENTO_KEY = 'factura_venta_costo_ventas'.freeze
      EVENTO_REVERSA_KEY = 'conduce_costo_ventas_reversion'.freeze

      def procesar!(conduce:, detalle:, movimiento_wac:, actor:)
        if detalle&.contabilidad_habilitada_snapshot.nil?
          raise ReglaIncompletaError, ['El detalle no conserva el snapshot de contabilidad; no se puede determinar de forma segura si corresponde crear COGS.']
        end
        requiere_cogs = detalle&.contabilidad_habilitada_snapshot == true
        return nil unless requiere_cogs
        raise ReglaIncompletaError, ['El COGS de conduce requiere una transacción abierta con lock del ledger.'] unless ActiveRecord::Base.connection.transaction_open?
        Inventario::Ledger.lock!

        validar_salida!(conduce, detalle, movimiento_wac, actor)
        fecha = conduce.fecha_equivalente.to_date
        plantillas = PlantillaAsientoAutomatico.vigente(EVENTO_KEY, fecha).limit(2).to_a
        raise ReglaIncompletaError, ['No hay una plantilla publicada y vigente para contabilizar el costo de ventas. Complete y publique factura_venta_costo_ventas.'] if plantillas.empty?
        raise ReglaIncompletaError, ['Hay más de una versión publicada y vigente para el costo de ventas.'] if plantillas.length > 1
        validar_plantilla!(plantillas.first)

        propuesta = Generador.new.proponer(
          plantilla: plantillas.first,
          fecha: fecha,
          evento_key: EVENTO_KEY,
          origen_type: 'DetalleConduce',
          origen_id: detalle.id,
          revision: 1,
          importes: {},
          importes_por_detalle: { detalle.id.to_s => { valor_funcional: movimiento_wac.valor_funcional } },
          contexto: { tercero: tercero_para(detalle, conduce), detalles: [detalle] },
          conversion_factor: BigDecimal('1')
        )
        Persistidor.new.procesar(
          propuesta: propuesta,
          usuario_creador_id: actor.id,
          comentario: "Costo de ventas del conduce ##{conduce.numero_conduce}, línea ##{detalle.id}"
        )
      end

      def revertir!(reversion:, detalles:, actor:, evento_key: EVENTO_KEY, evento_reversa_key: EVENTO_REVERSA_KEY)
        return nil if Array(detalles).empty?
        raise ReglaIncompletaError, ['La reversa requiere usuario autenticado.'] unless actor&.persisted?
        raise ReglaIncompletaError, ['La reversa de COGS requiere una transacción abierta.'] unless ActiveRecord::Base.connection.transaction_open?
        Inventario::Ledger.lock!
        PeriodoFiscal.with_open_period_for!(reversion.fecha_efectiva)

        eventos = ContabilizacionAutomatica.where(
          evento_key: evento_key,
          origen_type: 'DetalleConduce',
          origen_id: Array(detalles).map(&:id),
          revision: 1,
          estado: 'procesada'
        ).order(:origen_id).lock.to_a
        raise ReglaIncompletaError, ['No existe asiento COGS histórico para cada despacho al_conducir; no se puede revertir parcialmente.'] unless eventos.length == Array(detalles).length
        raise ReglaIncompletaError, ['El conduce ya tiene un asiento compensatorio.'] if ContabilizacionAutomatica.exists?(
          evento_key: evento_reversa_key, origen_type: 'ReversionCabeceraConduce', origen_id: reversion.id, revision: 1
        )

        asientos = eventos.map do |evento|
          asiento = evento.cabeza_asiento_contable
          unless evento.procesada_historicamente? && asiento&.persisted? && asiento.estado && asiento.is_validated
            raise ReglaIncompletaError, ['Un asiento COGS original no está activo y validado; no se puede revertir.']
          end
          asiento
        end
        lineas_originales = asientos.flat_map { |asiento| asiento.detalles_asientos_contables.order(:id).to_a }
        raise ReglaIncompletaError, ['Los asientos COGS originales no contienen líneas para compensar.'] if lineas_originales.empty?

        lineas = lineas_originales.map.with_index do |original, index|
          cuenta = CuentaContable.find_by(id: original.cuenta_contable_auxiliar_id, estado: true, is_control: false)
          control = cuenta && CuentaContable.find_by(id: cuenta.cuenta_control_id, estado: true, is_control: true)
          raise ReglaIncompletaError, ['Falta una cuenta histórica activa para compensar el COGS del conduce.'] unless cuenta && control

          {
            orden: index + 1,
            concepto: "Reversa COGS conduce: #{original.rol_contable || original.id}"[0, 255],
            cuenta_contable_auxiliar_id: cuenta.id,
            cuenta_contable_control_id: control.id,
            valor_debito: original.valor_credito,
            valor_credito: original.valor_debito,
            cuenta_comun: original.cuenta_comun,
            rol_contable: original.rol_contable,
            tercero_type: original.tercero_type,
            tercero_id: original.tercero_id,
            origen_type: 'ReversionCabeceraConduce',
            origen_id: reversion.id,
            origen_detalle_type: original.origen_detalle_type,
            origen_detalle_id: original.origen_detalle_id,
            entidad_type: original.entidad_type,
            entidad_id: original.entidad_id
          }
        end
        identidad = { evento_key: evento_reversa_key, origen_type: 'ReversionCabeceraConduce', origen_id: reversion.id, revision: 1 }
        propuesta = identidad.merge(
          plantilla_key: eventos.first.plantilla_key,
          plantilla_version: eventos.first.plantilla_version,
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
          comentario: "Reversa contable del conduce ##{reversion.cabecera_conduce_id}: #{reversion.motivo}"[0, 255]
        )
      rescue PeriodoFiscal::PeriodoCerradoError, Inventario::Ledger::Error, ErrorPersistencia, ActiveRecord::RecordInvalid => error
        raise ReglaIncompletaError, [error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message]
      end

      private

      def validar_plantilla!(plantilla)
        plantilla.validar_completa!
        lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a
        lados = { 'costo_ventas' => 'debito', 'inventario' => 'credito' }
        lineas_validas = lineas.length == 2 && lineas.all? { |linea|
          linea.ambito == 'detalle' && linea.importe_key == 'valor_funcional' &&
            lados[linea.rol_contable_semantico(EVENTO_KEY)] == linea.lado
        }
        unless lineas_validas
          raise ReglaIncompletaError, ['La plantilla de COGS por despacho debe tener una línea detalle débito de costo_ventas y otra crédito de inventario, ambas por valor_funcional.']
        end
      end

      def validar_salida!(conduce, detalle, movimiento_wac, actor)
        factura = detalle&.detalle_factura&.cabecera_factura
        identidad_base = conduce&.persisted? && conduce.estado? && detalle&.persisted? && detalle.cabecera_conduce_id == conduce.id &&
          movimiento_wac&.persisted? && movimiento_wac.origen_type == 'CabeceraConduce' &&
          movimiento_wac.origen_id == conduce.id && movimiento_wac.origen_detalle_type == 'DetalleConduce' &&
          movimiento_wac.origen_detalle_id == detalle.id && movimiento_wac.tipo == 'venta' &&
          movimiento_wac.direccion == 'salida' && movimiento_wac.cantidad_base.to_d == detalle.cantidad_en_unidades.to_d &&
          movimiento_wac.valor_funcional.to_d.positive? && actor&.persisted?
        independiente = identidad_base && detalle.detalle_factura_id.nil? &&
          detalle.cogs_conduce_independiente_snapshot == 'al_conducir' &&
          detalle.contabilidad_habilitada_snapshot == true && detalle.evento_salida_factura_adelantada.blank?
        adelantada = identidad_base && detalle.evento_salida_factura_adelantada == 'al_conducir' &&
          factura&.persisted? && factura.estado? && factura.is_adelantada? &&
          factura.evento_salida_factura_adelantada == 'al_conducir' &&
          detalle.contabilidad_habilitada_snapshot == true
        consistente = independiente || adelantada
        raise ReglaIncompletaError, ['El COGS requiere un movimiento WAC verificable por el detalle del conduce.'] unless consistente
        evento_fisico = independiente ? 'conduce_salida' : 'al_conducir'
        fuentes_fisicas = MovimientosInventario.where(
          origen_type: 'CabeceraConduce', origen_id: conduce.id, origen_detalle_type: 'DetalleConduce',
          origen_detalle_id: detalle.id, articulo_id: detalle.articulo_id
        ).to_a
        fuente_fisica = fuentes_fisicas.one? && fuentes_fisicas.first
        unless fuente_fisica && fuente_fisica.evento == evento_fisico && fuente_fisica.reversa_de_id.nil? &&
            !fuente_fisica.reversa && OperadoresMovimiento.return_operador(fuente_fisica.accion) == '-' &&
            fuente_fisica.cantidad_en_unidades.to_d == detalle.cantidad_en_unidades.to_d
          raise ReglaIncompletaError, ['El COGS requiere una única salida física exacta y activa del detalle del conduce.']
        end
        fuentes_wac = MovimientoInventarioValorizado.where(
          origen_type: 'CabeceraConduce', origen_id: conduce.id, origen_detalle_type: 'DetalleConduce',
          origen_detalle_id: detalle.id, articulo_id: detalle.articulo_id, tipo: 'venta', direccion: 'salida'
        ).to_a
        unless fuentes_wac.one? && fuentes_wac.first.id == movimiento_wac.id &&
            movimiento_wac.reversa_de_id.nil? && !movimiento_wac.reverso
          raise ReglaIncompletaError, ['El COGS requiere una única salida WAC exacta y activa del detalle del conduce.']
        end
        PeriodoFiscal.with_open_period_for!(conduce.fecha_equivalente.to_date)
      end

      def tercero_para(detalle, conduce)
        factura = detalle.detalle_factura&.cabecera_factura
        return factura.cliente if factura&.is_adelantada?

        conduce.cliente
      end
    end
  end
end
