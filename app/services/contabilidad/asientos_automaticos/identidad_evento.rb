require 'digest'
require 'json'
require 'bigdecimal'
require 'date'

module Contabilidad
  module AsientosAutomaticos
    class IdentidadEvento
      def self.clave(evento_key:, origen_type:, origen_id:, revision:)
        revision = revision_entero!(revision)
        payload = [evento_key.to_s, origen_type.to_s, origen_id.to_s, revision]
        Digest::SHA256.hexdigest(JSON.generate(payload))
      end

      def self.fingerprint(propuesta)
        contenido = {
          plantilla_key: value(propuesta, :plantilla_key),
          plantilla_version: value(propuesta, :plantilla_version),
          fecha: value(propuesta, :fecha),
          total_debito: value(propuesta, :total_debito),
          total_credito: value(propuesta, :total_credito),
          lineas: value(propuesta, :lineas)
        }
        Digest::SHA256.hexdigest(JSON.generate(canonicalizar(contenido)))
      end

      def self.revision_entero!(revision)
        unless revision.is_a?(Integer) || revision.to_s.match?(/\A[1-9]\d*\z/)
          raise ArgumentError, 'revision debe ser un entero positivo explícito.'
        end
        numero = Integer(revision)
        raise ArgumentError, 'revision debe ser un entero positivo explícito.' unless numero.positive?
        numero
      end

      def self.canonicalizar(value)
        case value
        when BigDecimal
          value.to_s('F')
        when Date, Time, DateTime
          value.iso8601
        when Hash
          value.keys.sort_by(&:to_s).each_with_object({}) do |key, result|
            result[key.to_s] = canonicalizar(value[key])
          end
        when Array
          value.map { |item| canonicalizar(item) }
        else
          value
        end
      end

      def self.value(hash, key)
        return hash[key] if hash.respond_to?(:key?) && hash.key?(key)
        return hash[key.to_s] if hash.respond_to?(:key?) && hash.key?(key.to_s)

        nil
      end
    end
  end
end
