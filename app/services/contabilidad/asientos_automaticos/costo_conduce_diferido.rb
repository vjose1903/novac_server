require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    # Integrated with the dispatch outflow path, but unreachable while the global
    # al_facturar gate remains closed pending invoice/credit-note allocation work.
    class CostoConduceDiferido
      EVENTO_KEY = 'conduce_independiente_costo_diferido'.freeze
      EVENTO_REVERSA_KEY = 'conduce_costo_diferido_reversion'.freeze

      def procesar!(conduce:, detalle:, movimiento_wac:, actor:)
        raise ReglaIncompletaError, ['El costo diferido requiere una transacción abierta con lock del ledger.'] unless ActiveRecord::Base.connection.transaction_open?
        Inventario::Ledger.lock!
        if detalle&.persisted? && detalle.cogs_conduce_independiente_snapshot == 'al_facturar' && detalle.contabilidad_habilitada_snapshot == false
          return nil
        end
        unless actor&.persisted? && detalle&.persisted? && detalle.cabecera_conduce_id == conduce&.id &&
            detalle.detalle_factura_id.nil? && detalle.evento_salida_factura_adelantada.blank? &&
            detalle.cogs_conduce_independiente_snapshot == 'al_facturar' && detalle.contabilidad_habilitada_snapshot == true
          raise ReglaIncompletaError, ['Solo un conduce independiente al_facturar con snapshot contable activo puede diferir COGS.']
        end
        raise ReglaIncompletaError, ['La fecha del despacho debe pertenecer a un período abierto.'] unless conduce.fecha_equivalente
        fecha = conduce.fecha_equivalente.to_date
        PeriodoFiscal.with_open_period_for!(fecha)
        fuente_wac = MovimientoInventarioValorizado.where(
          origen_type: 'CabeceraConduce', origen_id: conduce.id,
          origen_detalle_type: 'DetalleConduce', origen_detalle_id: detalle.id,
          articulo_id: detalle.articulo_id, tipo: 'venta', direccion: 'salida',
          reversa_de_id: nil
        ).to_a
        fuente_wac = fuente_wac.reject { |movimiento| movimiento.reverso.present? }
        unless fuente_wac.one? && fuente_wac.first.id == movimiento_wac&.id &&
            fuente_wac.first.cantidad_base.to_d == detalle.cantidad_en_unidades.to_d &&
            fuente_wac.first.valor_funcional.to_d.positive?
          raise ReglaIncompletaError, ['El asiento diferido debe usar la única salida WAC histórica y activa del despacho.']
        end
        monto_diferido = fuente_wac.first.valor_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP)
        raise ReglaIncompletaError, ['El costo diferido redondea a cero a seis decimales; no se puede crear un asiento vacío.'] unless monto_diferido.positive?
        # The generator verifies the persisted physical issue and unique WAC issue
        # before allowing this event to post.
        plantilla = plantilla_vigente!(fecha)
        propuesta = Generador.new.proponer(
          plantilla: plantilla, fecha: fecha, evento_key: EVENTO_KEY,
          origen_type: 'DetalleConduce', origen_id: detalle.id, revision: 1,
          importes: {},
          importes_por_detalle: { detalle.id.to_s => { valor_funcional: monto_diferido } },
          contexto: { tercero: conduce.cliente, detalles: [detalle] }, conversion_factor: BigDecimal('1')
        )
        Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Costo diferido del conduce ##{conduce.numero_conduce}, línea ##{detalle.id}"
        )
      rescue PeriodoFiscal::PeriodoCerradoError, Inventario::Ledger::Error, ErrorPersistencia, ActiveRecord::RecordInvalid => error
        raise ReglaIncompletaError, [error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message]
      end

      def revertir!(reversion:, detalles:, actor:)
        CostoConduce.new.revertir!(
          reversion: reversion,
          detalles: detalles,
          actor: actor,
          evento_key: EVENTO_KEY,
          evento_reversa_key: EVENTO_REVERSA_KEY
        )
      end

      private

      def plantilla_vigente!(fecha)
        plantillas = PlantillaAsientoAutomatico.vigente(EVENTO_KEY, fecha).limit(2).to_a
        raise ReglaIncompletaError, ['No existe una plantilla publicada vigente para el costo diferido de conduces independientes.'] if plantillas.empty?
        raise ReglaIncompletaError, ['Hay más de una plantilla vigente para el costo diferido de conduces independientes.'] if plantillas.length > 1
        plantillas.first.validar_completa!
        plantillas.first
      end
    end
  end
end
