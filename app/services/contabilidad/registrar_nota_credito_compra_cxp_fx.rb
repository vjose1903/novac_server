require 'bigdecimal'

module Contabilidad
  class RegistrarNotaCreditoCompraCxpFx
    class Error < StandardError; end
    EVENTO = 'nota_credito_compra_fx'.freeze
    LOCK_GLOBAL = 'cxp-fx-transactions'.freeze
    LOCK_PREFIX = 'cxp-fx-factura'.freeze

    def self.call(nota_id:)
      new(nota_id: nota_id).call
    end

    def initialize(nota_id:)
      @nota_id = nota_id.to_i
    end

    # This service never creates or assumes a posting. It only appends the CxP
    # movement after the dynamic GL writer has completed and validated the event.
    def call
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!(LOCK_GLOBAL)
        @nota = NotaCreditoCompra.lock.find_by(id: @nota_id)
        raise Error, 'No se encontró la nota de crédito de compra.' unless @nota
        @factura = CabeceraFactura.lock.find_by(id: @nota.cabecera_factura_id)
        raise Error, 'No se encontró la factura CxP asociada a la nota.' unless @factura
        AdvisoryLock.acquire!("#{LOCK_PREFIX}:#{@factura.id}")

        existente = PartidaCuentaPagarDivisa.lock.find_by(evento: 'nota_credito_compra', nota_credito_compra_id: @nota.id)
        next existente if existente
        raise Error, 'La captura dispuesta localmente no puede afectar el saldo CxP.' if @nota.dispuesta?

        _contabilizacion, _asiento, detalle = posting_procesado!
        PeriodoFiscal.with_open_period_for!(@nota.fecha_equivalente)
        origen = origen_factura!
        validar_sin_pagos!
        saldo_divisa, saldo_funcional = saldo_actual!(origen)
        importe_divisa = decimal!(@nota.importe_divisa, 'Importe de NC')
        importe_funcional = decimal!(@nota.importe_funcional_estimado, 'Importe funcional de NC')
        raise Error, 'La NC excede el saldo extranjero abierto de la factura.' if importe_divisa > saldo_divisa
        raise Error, 'La NC excede el valor funcional abierto de la factura.' if importe_funcional > saldo_funcional
        validar_linea_cxp!(detalle, origen, importe_funcional)

        partida = PartidaCuentaPagarDivisa.create!(
          cabecera_factura: @factura, suplidor: @nota.suplidor, divisa: @nota.divisa,
          tasa_cambio: origen.tasa_cambio, detalle_asiento_contable: detalle,
          evento: 'nota_credito_compra', lado: 'debito', fuente_tasa: 'valor_en_libros',
          divisa_codigo_snapshot: @nota.divisa_codigo_snapshot,
          idempotency_key: "nota_credito_compra_fx:#{@nota.id}", revision: 1,
          fecha_operacion: @nota.fecha_equivalente, fecha_tasa: origen.fecha_tasa,
          importe_divisa: importe_divisa, tasa_aplicada: @nota.tasa_factura_snapshot,
          importe_funcional: importe_funcional, nota_credito_compra: @nota
        )
        balance_nuevo = (saldo_divisa - importe_divisa).round(6, BigDecimal::ROUND_HALF_UP)
        @factura.update!(balance: balance_nuevo.to_f)
        partida
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : error.message
    end

    private

    def posting_procesado!
      contabilizacion = ContabilizacionAutomatica.lock.find_by(
        evento_key: EVENTO, origen_type: 'NotaCreditoCompra', origen_id: @nota.id, estado: 'procesada'
      )
      asiento = contabilizacion&.cabeza_asiento_contable
      raise Error, 'La NC sigue pendiente: primero debe existir un posting automático procesado y validado.' unless
        contabilizacion&.procesada_historicamente? && asiento&.estado? && asiento&.is_validated?
      raise Error, 'La fecha del posting debe coincidir con la fecha equivalente de la NC.' unless
        asiento.fecha_equivalente&.to_date == @nota.fecha_equivalente.to_date

      lineas = asiento.detalles_asientos_contables.where(
        origen_type: 'NotaCreditoCompra', origen_id: @nota.id, rol_contable: 'cuenta_por_pagar_fx'
      ).order(:id).to_a
      raise Error, 'El posting debe contener una única línea CxP FX para la nota.' unless lineas.one?

      [contabilizacion, asiento, lineas.first]
    end

    def origen_factura!
      partidas = PartidaCuentaPagarDivisa.where(cabecera_factura_id: @factura.id, evento: 'factura', lado: 'credito').order(:id).lock.to_a
      raise Error, 'La factura no conserva una única partida CxP FX inicial.' unless partidas.one?
      partidas.first
    end

    def validar_sin_pagos!
      pagos = PartidaCuentaPagarDivisa.where(cabecera_factura_id: @factura.id, evento: 'pago')
      reversas = PartidaCuentaPagarDivisa.where(evento: 'reversa').select(:partida_origen_id)
      raise Error, 'No se puede contabilizar una NC después de pagos FX; revierta primero el pago completo.' if
        pagos.where.not(id: reversas).exists?
    end

    def saldo_actual!(origen)
      movimientos = PartidaCuentaPagarDivisa.where(cabecera_factura_id: @factura.id)
        .where.not(evento: 'factura').order(:fecha_operacion, :id).lock.to_a
      raise Error, 'No se puede insertar una NC histórica antes de movimientos CxP FX posteriores.' if
        movimientos.any? { |movimiento| movimiento.fecha_operacion.to_date > @nota.fecha_equivalente.to_date }

      saldo = movimientos.each_with_object({
        divisa: decimal!(origen.importe_divisa, 'Saldo inicial'),
        funcional: decimal!(origen.importe_funcional, 'Valor inicial')
      }) do |movimiento, acumulado|
        signo = movimiento.lado == 'credito' ? BigDecimal('1') : BigDecimal('-1')
        acumulado[:divisa] += signo * decimal!(movimiento.importe_divisa, 'Movimiento CxP FX')
        acumulado[:funcional] += signo * decimal!(movimiento.importe_funcional, 'Movimiento CxP FX')
      end
      balance = decimal!(@factura.balance, 'Balance operativo')
      raise Error, 'El balance operativo de la factura no coincide con el saldo actual del subledger CxP FX.' unless
        balance.round(6, BigDecimal::ROUND_HALF_UP) == saldo[:divisa].round(6, BigDecimal::ROUND_HALF_UP)
      [saldo[:divisa], saldo[:funcional]]
    end

    def validar_linea_cxp!(detalle, origen, importe)
      original = origen.detalle_asiento_contable
      coincide = detalle.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP) == importe &&
        detalle.valor_credito.to_d.zero? &&
        detalle.cuenta_contable_auxiliar_id.to_s == original.cuenta_contable_auxiliar_id.to_s &&
        detalle.cuenta_contable_control_id.to_s == original.cuenta_contable_control_id.to_s &&
        detalle.entidad_type.to_s == original.entidad_type.to_s &&
        detalle.entidad_id.to_s == original.entidad_id.to_s &&
        detalle.cuenta_comun == original.cuenta_comun &&
        detalle.tercero_type == 'Suplidor' && detalle.tercero_id.to_s == @nota.suplidor_id.to_s
      raise Error, 'La línea CxP del posting debe usar la cuenta y suplidor históricos por el importe funcional exacto.' unless coincide
    end

    def decimal!(value, label)
      amount = BigDecimal(value.to_s)
      raise Error, "#{label} debe ser finito y no negativo." unless amount.finite? && !amount.negative?
      amount.round(6, BigDecimal::ROUND_HALF_UP)
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, "#{label} no es válido."
    end
  end
end
