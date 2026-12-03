module Contabilidad
  class ConciliacionBancariaLock
    LOCK_PREFIX = 'conciliacion-bancaria-gl-account'.freeze

    def self.lock_and_check_closed!(cuenta_ids:, fechas:)
      connection = ActiveRecord::Base.connection
      ids = cuenta_ids.compact.map(&:to_i).uniq.sort
      return nil if ids.empty?
      raise 'El lock GL de conciliación requiere una transacción activa.' unless connection.transaction_open?

      ids.each { |id| AdvisoryLock.acquire!("#{LOCK_PREFIX}:#{id}", connection: connection) }

      fechas.compact.map(&:to_date).uniq.each do |fecha|
        conciliacion = ::ConciliacionBancaria.where(cuenta_contable_id: ids, estado: 'cerrada')
          .where('fecha_desde <= ? AND fecha_hasta >= ?', fecha, fecha).first
        next unless conciliacion

        return "La cuenta GL está cerrada en la conciliación bancaria ##{conciliacion.id} para #{fecha.iso8601}; no se puede alterar su asiento."
      end

      nil
    end
  end
end
