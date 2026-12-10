require 'digest'
require 'json'

module Contabilidad
  class DisponerNotaCreditoCompra
    class Error < StandardError; end
    LOCK_GLOBAL = 'cxp-fx-transactions'.freeze
    LOCK_PREFIX = 'cxp-fx-factura'.freeze

    def self.call(nota_id:, params:, actor:)
      new(nota_id: nota_id, params: params, actor: actor).call
    end

    def initialize(nota_id:, params:, actor:)
      @nota_id = nota_id.to_i
      @params = params.to_unsafe_h.deep_symbolize_keys
      @actor = actor
    end

    def call
      request_key = @params[:request_key].to_s.strip
      raise Error, 'Debe enviar una clave de solicitud para disponer la captura.' if request_key.blank?
      raise Error, 'La clave de solicitud no puede exceder 128 caracteres.' if request_key.length > 128
      raise Error, 'Esta acción requiere una sesión autorizada.' unless @actor

      fecha = Date.iso8601(@params[:fecha_disposicion].to_s)
      motivo = @params[:motivo].to_s.strip
      raise Error, 'El motivo es obligatorio y no puede superar 2000 caracteres.' if motivo.blank? || motivo.length > 2000
      fingerprint = Inventario::Idempotency.fingerprint({
        nota_credito_compra_id: @nota_id, fecha_disposicion: fecha.iso8601,
        motivo: motivo, actor_id: @actor.id
      })

      DisposicionNotaCreditoCompra.transaction do
        AdvisoryLock.acquire!("nota-credito-compra-disposicion-request:#{request_key}")
        existente = DisposicionNotaCreditoCompra.lock.find_by(request_key: request_key)
        if existente
          raise Error, 'La clave de solicitud ya se utilizó con otros datos.' unless existente.request_fingerprint == fingerprint
          next existente
        end

        AdvisoryLock.acquire!(LOCK_GLOBAL)
        nota = NotaCreditoCompra.lock.find_by(id: @nota_id)
        raise Error, 'No se encontró la captura de nota de crédito de compra.' unless nota
        factura = CabeceraFactura.lock.find_by(id: nota.cabecera_factura_id)
        raise Error, 'No se encontró la factura de compra asociada.' unless factura
        AdvisoryLock.acquire!("#{LOCK_PREFIX}:#{factura.id}")
        raise Error, 'Una nota de crédito contabilizada no puede descartarse localmente; requiere una reversa contable compensatoria.' if nota.contabilizada?
        document_key = normalizar_numero(nota.numero_documento)
        AdvisoryLock.acquire!("nota-credito-compra-documento:#{nota.suplidor_id}:#{document_key}")
        raise Error, 'La captura ya fue marcada como no aplicable.' if nota.dispuesta?

        reserva = NotaCreditoCompraReservaDocumento.lock.find_by(nota_credito_compra_id: nota.id)
        raise Error, 'No se encontró la reserva activa del documento; requiere revisión administrativa.' unless reserva

        disposicion = DisposicionNotaCreditoCompra.create!(
          nota_credito_compra: nota, user: @actor,
          request_key: request_key, request_fingerprint: fingerprint,
          fecha_disposicion: fecha, motivo: motivo
        )
        reserva.destroy!
        disposicion
      end
    rescue ArgumentError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      raise Error, 'Ya existe una captura activa de ese documento para el suplidor.' if error.is_a?(ActiveRecord::RecordNotUnique)
      raise Error, error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : error.message
    end

    private

    def normalizar_numero(value)
      value.to_s.gsub(/\s+/, '').upcase
    end
  end
end
