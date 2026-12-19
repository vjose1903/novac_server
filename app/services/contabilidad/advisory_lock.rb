require 'digest'

module Contabilidad
  class AdvisoryLock
    def self.acquire_cxc_fx_facturas!(factura_ids)
      PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura_ids).distinct.order(:cabecera_factura_id)
        .pluck(:cabecera_factura_id).each do |id|
          acquire!("cxc-fx-cobro:factura:#{id}")
        end
    end

    def self.acquire!(key, connection: ActiveRecord::Base.connection)
      raise 'Advisory lock requires an open transaction.' unless connection.transaction_open?

      signed_key = Digest::SHA256.hexdigest(key.to_s)[0, 16].to_i(16)
      signed_key -= (1 << 64) if signed_key >= (1 << 63)
      connection.select_value("SELECT pg_advisory_xact_lock(#{signed_key})")
    end
  end
end
