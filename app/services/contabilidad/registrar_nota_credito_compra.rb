require 'bigdecimal'

module Contabilidad
  class RegistrarNotaCreditoCompra
    class Error < StandardError; end
    LOCK_GLOBAL = 'cxp-fx-transactions'.freeze
    LOCK_PREFIX = 'cxp-fx-factura'.freeze

    def self.call(params:, actor:)
      new(params: params, actor: actor).call
    end

    def initialize(params:, actor:)
      @params = params.to_unsafe_h.deep_symbolize_keys
      @actor = actor
    end

    def call
      key = Inventario::Idempotency.key_from(@params)
      raise Error, 'Esta acción requiere una sesión autorizada.' unless @actor

      payload = {
        cabecera_factura_id: @params[:cabecera_factura_id],
        suplidor_id: @params[:suplidor_id],
        numero_documento: @params[:numero_documento].to_s.strip,
        tipo_documento: @params[:tipo_documento].to_s,
        fecha_documento: @params[:fecha_documento].to_s,
        fecha_equivalente: @params[:fecha_equivalente].to_s,
        importe_divisa: @params[:importe_divisa].to_s,
        descripcion: @params[:descripcion].to_s.strip,
        actor_id: @actor.id
      }
      fingerprint = Inventario::Idempotency.fingerprint(payload)

      NotaCreditoCompra.transaction do
        AdvisoryLock.acquire!("nota-credito-compra-request:#{key}")
        existing = NotaCreditoCompra.lock.find_by(idempotency_key: key)
        if existing
          raise Error, 'La clave de idempotencia ya se utilizó con otros datos.' unless existing.request_fingerprint == fingerprint
          next existing
        end

        AdvisoryLock.acquire!(LOCK_GLOBAL)
        invoice = CabeceraFactura.lock.find_by(id: @params[:cabecera_factura_id])
        raise Error, 'No se encontró la factura de compra seleccionada.' unless invoice
        AdvisoryLock.acquire!("#{LOCK_PREFIX}:#{invoice.id}")
        supplier = Suplidor.find_by(id: @params[:suplidor_id])
        validar_factura!(invoice, supplier)
        numero_normalizado = normalizar_numero(payload[:numero_documento])
        raise Error, 'El número de documento es obligatorio.' if numero_normalizado.blank?
        AdvisoryLock.acquire!("nota-credito-compra-documento:#{supplier.id}:#{numero_normalizado}")
        if NotaCreditoCompraReservaDocumento.exists?(suplidor_id: supplier.id, numero_documento_normalizado: numero_normalizado)
          raise Error, 'Ya existe una captura activa de ese documento para el suplidor.'
        end

        date = Date.iso8601(@params[:fecha_equivalente].to_s)
        PeriodoFiscal.with_open_period_for!(date)
        source = PartidaCuentaPagarDivisa.where(cabecera_factura_id: invoice.id, evento: 'factura').order(:id).last
        asiento = source&.detalle_asiento_contable&.cabeza_asiento_contable
        raise Error, 'La factura no tiene una partida CxP FX histórica contabilizada y validada.' unless
          source && asiento&.estado? && asiento.is_validated?

        amount = decimal!(@params[:importe_divisa], 'El importe de la nota')
        available_fx, available_functional = saldo_disponible(invoice, source)
        raise Error, 'El importe debe ser mayor que cero.' unless amount.positive?
        raise Error, 'El importe de la nota excede el saldo FX disponible de la factura.' if amount > available_fx
        carrying = amount == available_fx ? available_functional : (amount * source.tasa_aplicada).round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'El importe funcional calculado no es válido para el saldo de la factura.' unless carrying.positive? && carrying <= available_functional

        nota = NotaCreditoCompra.create!(
          cabecera_factura: invoice, suplidor: supplier, user: @actor,
          divisa: source.divisa, tasa_cambio: source.tasa_cambio,
          numero_documento: payload[:numero_documento], tipo_documento: payload[:tipo_documento],
          divisa_codigo_snapshot: source.divisa_codigo_snapshot, estado: 'pendiente_contabilizar',
          idempotency_key: key, request_fingerprint: fingerprint,
          fecha_documento: Date.iso8601(payload[:fecha_documento]), fecha_equivalente: date,
          importe_divisa: amount, tasa_factura_snapshot: source.tasa_aplicada,
          importe_funcional_estimado: carrying, descripcion: payload[:descripcion].presence
        )
        NotaCreditoCompraReservaDocumento.create!(
          nota_credito_compra: nota, suplidor: supplier,
          numero_documento: payload[:numero_documento],
          numero_documento_normalizado: numero_normalizado
        )
        nota
      end
    rescue Inventario::Idempotency::Error, ArgumentError, ActiveRecord::RecordInvalid,
      ActiveRecord::RecordNotUnique, PeriodoFiscal::PeriodoCerradoError => error
      raise Error, 'Ya existe una nota de crédito con ese número para el suplidor.' if error.is_a?(ActiveRecord::RecordNotUnique)
      raise Error, error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message
    end

    private

    def validar_factura!(invoice, supplier)
      raise Error, 'Solo se pueden registrar notas FX para facturas de compra a crédito.' unless
        invoice.tipo.to_s.casecmp('compra').zero? && invoice.condicion.to_s.downcase == 'crédito'
      raise Error, 'La factura debe estar activa.' unless invoice.estado?
      raise Error, 'La factura no corresponde al suplidor seleccionado.' unless supplier && invoice.suplidor_id == supplier.id
      raise Error, 'La nota recibida debe usar una divisa extranjera.' unless invoice.divisa && invoice.divisa.is_principal == false
      already_paid = PartidaCuentaPagarDivisa.where(cabecera_factura_id: invoice.id, evento: 'pago')
        .where.not(id: PartidaCuentaPagarDivisa.where(evento: 'reversa').select(:partida_origen_id)).exists?
      raise Error, 'No se puede registrar la nota después de un pago FX de esta factura.' if already_paid
    end

    def saldo_disponible(invoice, source)
      pending_notes = NotaCreditoCompra.no_dispuestas.where(cabecera_factura_id: invoice.id, estado: 'pendiente_contabilizar')
      fx = source.importe_divisa - pending_notes.sum(:importe_divisa)
      functional = source.importe_funcional - pending_notes.sum(:importe_funcional_estimado)
      [fx, functional]
    end

    def decimal!(value, label)
      amount = BigDecimal(value.to_s)
      raise Error, "#{label} debe ser un número finito válido." unless amount.finite?
      amount
    rescue ArgumentError
      raise Error, "#{label} debe ser un número finito válido."
    end

    def normalizar_numero(value)
      value.to_s.gsub(/\s+/, '').upcase
    end
  end
end
