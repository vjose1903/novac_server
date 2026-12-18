require 'digest'

module Contabilidad
  class RevertirNotaCreditoCompraCxpFx
    class Error < StandardError; end
    EVENTO_REVERSA = 'nota_credito_compra_fx_reversa'.freeze
    LOCK_GLOBAL = 'cxp-fx-transactions'.freeze
    LOCK_PREFIX = 'cxp-fx-factura'.freeze

    def self.call(nota_id:, params:, actor:)
      new(nota_id: nota_id, params: params, actor: actor).call
    end

    def initialize(nota_id:, params:, actor:)
      @nota_id = nota_id.to_i
      @params = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.deep_symbolize_keys : params.to_h.deep_symbolize_keys
      @actor = actor
    end

    def call
      key = @params[:request_key].to_s.strip
      raise Error, 'Debe enviar una clave de solicitud para la reversa.' if key.blank? || key.length > 180
      raise Error, 'Esta acción requiere una sesión autorizada.' unless @actor
      @fecha = Date.iso8601(@params[:fecha_efectiva].to_s)
      @motivo = @params[:motivo].to_s.strip
      raise Error, 'El motivo de reversa es obligatorio y no puede superar 1000 caracteres.' if @motivo.blank? || @motivo.length > 1000
      fingerprint = Inventario::Idempotency.fingerprint({
        nota_credito_compra_id: @nota_id, fecha_efectiva: @fecha.iso8601,
        motivo: @motivo, actor_id: @actor.id
      })

      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("nota-credito-compra-fx-reversa-request:#{key}")
        existente = ReversionNotaCreditoCompra.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
          partida_existente = PartidaCuentaPagarDivisa.lock.find_by(
            reversion_nota_credito_compra_id: existente.id, evento: 'reversa_nota_credito_compra'
          )
          raise Error, 'La reversa existe, pero no tiene su partida CxP FX asociada.' unless partida_existente

          next partida_existente
        end

        Inventario::Ledger.lock!
        AdvisoryLock.acquire!(LOCK_GLOBAL)
        @nota = NotaCreditoCompra.lock.find_by(id: @nota_id)
        raise Error, 'No se encontró la nota de crédito de compra.' unless @nota
        @factura = CabeceraFactura.lock.find_by(id: @nota.cabecera_factura_id)
        raise Error, 'No se encontró la factura CxP asociada a la nota.' unless @factura
        AdvisoryLock.acquire!("#{LOCK_PREFIX}:#{@factura.id}")
        PeriodoFiscal.with_open_period_for!(@fecha)
        @partida_original = PartidaCuentaPagarDivisa.lock.find_by(
          nota_credito_compra_id: @nota.id, evento: 'nota_credito_compra'
        )
        raise Error, 'La NC no tiene una partida CxP FX contabilizada que se pueda revertir.' unless @partida_original
        raise Error, 'La nota de crédito de compra ya fue revertida.' if @nota.revertida?
        raise Error, 'La fecha de reversa no puede ser anterior a la fecha original.' if @fecha < @partida_original.fecha_operacion
        validar_ultima_actividad!
        saldo_previo_divisa = saldo_actual_divisa!

        @posting_original = ContabilizacionAutomatica.lock.find_by(
          evento_key: 'nota_credito_compra_fx', origen_type: 'NotaCreditoCompra', origen_id: @nota.id, estado: 'procesada'
        )
        @asiento_original = @posting_original&.cabeza_asiento_contable
        Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.revertir!(
          nota: @nota, fecha_efectiva: @fecha, motivo: @motivo, actor: @actor
        )
        @posting_reverso, @asiento_reverso, @detalle_reverso = posting_reverso_procesado!
        detalle_original = @partida_original.detalle_asiento_contable
        validar_linea_reversa!(detalle_original, @detalle_reverso)

        @reversion = ReversionNotaCreditoCompra.create!(
          nota_credito_compra: @nota, contabilizacion_automatica_original: @posting_original,
          contabilizacion_automatica_reversa: @posting_reverso,
          cabeza_asiento_original: @asiento_original, cabeza_asiento_reverso: @asiento_reverso,
          user: @actor, fecha_efectiva: @fecha, motivo: @motivo,
          request_key: key, request_fingerprint: fingerprint
        )
        partida = PartidaCuentaPagarDivisa.create!(
          cabecera_factura: @factura, suplidor: @nota.suplidor, divisa: @nota.divisa,
          tasa_cambio: @partida_original.tasa_cambio, detalle_asiento_contable: @detalle_reverso,
          evento: 'reversa_nota_credito_compra', lado: 'credito', fuente_tasa: 'reversa',
          divisa_codigo_snapshot: @partida_original.divisa_codigo_snapshot,
          idempotency_key: "nota_credito_compra_fx_reversa:#{@nota.id}", revision: 1,
          fecha_operacion: @fecha, fecha_tasa: @partida_original.fecha_tasa,
          importe_divisa: @partida_original.importe_divisa, tasa_aplicada: @partida_original.tasa_aplicada,
          importe_funcional: @partida_original.importe_funcional,
          partida_origen: @partida_original, reversion_nota_credito_compra: @reversion
        )
        @factura.actualizar_balance_desde_subledger_cxp_fx!(
          balance: (saldo_previo_divisa + decimal!(@partida_original.importe_divisa)).to_f
        )
        partida
      end
    rescue ArgumentError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : error.message
    end

    private

    def posting_reverso_procesado!
      posting = ContabilizacionAutomatica.lock.find_by(
        evento_key: EVENTO_REVERSA, origen_type: 'NotaCreditoCompra', origen_id: @nota.id, estado: 'procesada'
      )
      asiento = posting&.cabeza_asiento_contable
      raise Error, 'Primero debe existir el asiento compensatorio de reversa procesado y validado.' unless
        posting&.procesada_historicamente? && asiento&.estado? && asiento&.is_validated?
      raise Error, 'La fecha enviada debe coincidir con la fecha del asiento de reversa.' unless
        asiento.fecha_equivalente&.to_date == @fecha
      raise Error, 'La fecha del asiento reverso no puede ser anterior al posting original.' if
        @asiento_original&.fecha_equivalente && @asiento_original.fecha_equivalente.to_date > @fecha

      lineas = asiento.detalles_asientos_contables.where(
        origen_type: 'NotaCreditoCompra', origen_id: @nota.id, rol_contable: 'cuenta_por_pagar_fx'
      ).order(:id).to_a
      raise Error, 'El asiento reverso debe incluir una única línea CxP FX de la nota.' unless lineas.one?

      [posting, asiento, lineas.first]
    end

    def validar_linea_reversa!(original, reverso)
      espejo = reverso.valor_credito.to_d.round(6, BigDecimal::ROUND_HALF_UP) == original.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
        reverso.valor_debito.to_d.zero? &&
        reverso.cuenta_contable_auxiliar_id.to_s == original.cuenta_contable_auxiliar_id.to_s &&
        reverso.cuenta_contable_control_id.to_s == original.cuenta_contable_control_id.to_s &&
        reverso.tercero_type == original.tercero_type && reverso.tercero_id.to_s == original.tercero_id.to_s
      raise Error, 'La línea CxP de reversa no espejea la cuenta, suplidor y valor del posting original.' unless espejo
    end

    def validar_ultima_actividad!
      movimientos = PartidaCuentaPagarDivisa.where(cabecera_factura_id: @factura.id)
        .where.not(evento: 'factura').order(:created_at, :id).lock.to_a
      posteriores = movimientos.drop_while { |movimiento| movimiento.id != @partida_original.id }.drop(1)
      # Una NC posterior ya compensada no mantiene una dependencia económica activa.
      compensadas = posteriores.select { |m| m.evento == 'reversa_nota_credito_compra' }
        .filter_map do |reverso|
          original = posteriores.find { |m| m.id == reverso.partida_origen_id }
          reversion = reverso.reversion_nota_credito_compra
          next unless original&.evento == 'nota_credito_compra' && reversion &&
            reversion.nota_credito_compra_id == original.nota_credito_compra_id &&
            reverso.lado == 'credito' && original.lado == 'debito' &&
            reverso.importe_divisa == original.importe_divisa && reverso.importe_funcional == original.importe_funcional

          [original.id, reverso.id]
        end.flatten
      ultima = movimientos.last
      raise Error, 'Hay actividad CxP FX posterior; revierta primero los movimientos dependientes.' unless
        ultima && movimientos.any? { |m| m.id == @partida_original.id } && posteriores.all? { |m| compensadas.include?(m.id) }
    end

    def saldo_actual_divisa!
      origen = PartidaCuentaPagarDivisa.find_by!(cabecera_factura_id: @factura.id, evento: 'factura')
      movimientos = PartidaCuentaPagarDivisa.where(cabecera_factura_id: @factura.id)
        .where.not(evento: 'factura').to_a
      saldo = movimientos.reduce(decimal!(origen.importe_divisa)) do |anterior, movimiento|
        anterior + (movimiento.lado == 'credito' ? decimal!(movimiento.importe_divisa) : -decimal!(movimiento.importe_divisa))
      end
      raise Error, 'El balance operativo no coincide con el subledger CxP FX antes de la reversa.' unless
        decimal!(@factura.balance) == saldo.round(6, BigDecimal::ROUND_HALF_UP)
      saldo
    end

    def decimal!(value)
      amount = BigDecimal(value.to_s)
      raise Error, 'El importe CxP FX debe ser finito y no negativo.' unless amount.finite? && !amount.negative?
      amount.round(6, BigDecimal::ROUND_HALF_UP)
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, 'El importe CxP FX no es válido.'
    end
  end
end
