require 'digest'
require 'json'
require 'bigdecimal'

module Inventario
  class Idempotency
    class Error < StandardError; end
    class Conflict < StandardError; end

    def self.key_from(parameters, wrapper: nil)
      value = parameters[:idempotency_key]
      value ||= parameters.dig(wrapper, :idempotency_key) if wrapper
      key = value.to_s.strip
      raise Error, 'Debe enviar una clave de idempotencia para registrar el movimiento.' if key.empty?
      raise Error, 'La clave de idempotencia no puede exceder 128 caracteres.' if key.length > 128

      key
    end

    def self.payload_from(parameters, wrapper: nil)
      payload = parameters.respond_to?(:to_unsafe_h) ? parameters.to_unsafe_h : parameters.to_h
      payload = payload.deep_stringify_keys
      payload.delete('controller')
      payload.delete('action')
      payload.delete('format')
      payload.delete('idempotency_key')
      payload.delete('id')
      if wrapper && payload[wrapper.to_s].is_a?(Hash)
        payload[wrapper.to_s].delete('idempotency_key')
        payload[wrapper.to_s].delete('id')
      end
      payload
    end

    def self.fingerprint(payload)
      Digest::SHA256.hexdigest(JSON.generate(canonical(payload)))
    end

    def self.resolve!(record, fingerprint)
      return record if record.request_fingerprint == fingerprint

      raise Conflict, 'La clave de idempotencia ya se utilizó con datos distintos.'
    end

    def self.find_request!(entity_type:, action:, key:, fingerprint:)
      request = Inventario::IdempotencyRequest.lock.find_by(
        entity_type: entity_type,
        action: action,
        idempotency_key: key
      )
      request && resolve!(request, fingerprint)
    end

    def self.store_request!(entity_type:, action:, key:, fingerprint:, record_id:, actor_id:, response_payload:)
      Inventario::IdempotencyRequest.create!(
        entity_type: entity_type,
        action: action,
        idempotency_key: key,
        request_fingerprint: fingerprint,
        record_id: record_id,
        actor_id: actor_id,
        response_payload: response_payload
      )
    end

    def self.canonical(value)
      case value
      when Hash
        value.keys.map(&:to_s).sort.each_with_object({}) do |key, result|
          original_key = value.key?(key) ? key : value.keys.find { |candidate| candidate.to_s == key }
          result[key] = canonical(value[original_key])
        end
      when Array
        value.map { |item| canonical(item) }
      when BigDecimal
        value.to_s('F')
      else
        value
      end
    end
    private_class_method :canonical
  end
end
