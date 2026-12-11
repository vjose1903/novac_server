require 'digest'
require 'date'
require 'json'
require 'bigdecimal'

module Inventario
  class Ledger
    LOCK_KEY = 'inventario-ledger-v1'.freeze

    class Error < StandardError; end

    def self.lock!(connection: ActiveRecord::Base.connection)
      Contabilidad::AdvisoryLock.acquire!(LOCK_KEY, connection: connection)
    end

    def self.fingerprint(payload)
      Digest::SHA256.hexdigest(JSON.generate(canonicalizar(payload)))
    end

    # Acquires the shared ledger lock inside the caller's transaction before lookup.
    # A repeated key with a different canonical payload is a conflict, not a replay.
    def self.buscar_reintento!(request_key:, fingerprint:)
      raise Error, 'La clave y la huella de solicitud son obligatorias.' if request_key.blank? || fingerprint.blank?
      raise Error, 'La búsqueda idempotente requiere una transacción abierta.' unless ActiveRecord::Base.connection.transaction_open?

      lock!
      movimiento = MovimientoInventarioValorizado.find_by(request_key: request_key)
      return nil unless movimiento
      return movimiento if movimiento.request_fingerprint == fingerprint

      raise Error, 'La clave de solicitud ya fue utilizada con otros datos.'
    end

    def self.canonicalizar(valor)
      case valor
      when Hash
        valor.keys.sort_by(&:to_s).to_h do |key|
          [key.to_s, canonicalizar(valor[key])]
        end
      when Array
        valor.map { |item| canonicalizar(item) }
      when BigDecimal
        valor.to_s('F')
      when DateTime, Time
        valor.iso8601(6)
      when Date
        valor.iso8601
      else
        valor
      end
    end
    private_class_method :canonicalizar
  end
end
