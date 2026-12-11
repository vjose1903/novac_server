module Contabilidad
  class AtestacionesMonetariasDepositos
    class ErrorOperacion < StandardError; end

    def atestar!(deposito:, atributos:, actor:)
      raise ErrorOperacion, 'Debe iniciar sesión para atestar el origen monetario.' unless actor
      clave = atributos[:request_key].to_s.strip
      raise ErrorOperacion, 'La clave de idempotencia es obligatoria.' if clave.blank?
      obligatorios = %i[es_moneda_funcional_snapshot moneda_funcional_id divisa_id divisa_codigo_snapshot importe_divisa tasa_aplicada importe_funcional fuente_tasa referencia_evidencia motivo]
      raise ErrorOperacion, 'Complete moneda funcional, divisa, código, importe, tasa, fuente, evidencia y motivo.' if obligatorios.any? { |campo| atributos[campo].blank? && campo != :es_moneda_funcional_snapshot }
      raise ErrorOperacion, 'La clasificación de moneda funcional debe declararse explícitamente.' unless [true, false].include?(atributos[:es_moneda_funcional_snapshot])
      if atributos[:es_moneda_funcional_snapshot] == false && atributos[:divisa_id].to_s == atributos[:moneda_funcional_id].to_s
        raise ErrorOperacion, 'Una divisa declarada como extranjera debe ser distinta de la moneda funcional indicada en la evidencia.'
      end
      if atributos[:es_moneda_funcional_snapshot] == true && atributos[:divisa_id].to_s != atributos[:moneda_funcional_id].to_s
        raise ErrorOperacion, 'La divisa declarada como funcional debe coincidir con la moneda funcional indicada en la evidencia.'
      end
      if atributos[:es_moneda_funcional_snapshot] == true && atributos[:tasa_aplicada].to_d != BigDecimal('1')
        raise ErrorOperacion, 'Una atestación en moneda funcional requiere tasa original igual a 1.'
      end
      %i[divisa_codigo_snapshot fuente_tasa referencia_evidencia motivo].each do |campo|
        atributos[campo] = atributos[campo].to_s.strip
      end
      datos = atributos.except(:request_key).to_h.deep_stringify_keys.merge('actor_id' => actor.try(:id))
      huella = Digest::SHA256.hexdigest(datos.sort.to_h.to_json)
      ActiveRecord::Base.transaction do
        lock_id = Digest::SHA256.hexdigest("atestacion-monetaria-deposito:#{deposito.id}")[0, 15].to_i(16)
        ActiveRecord::Base.connection.execute("SELECT pg_advisory_xact_lock(#{lock_id})")
        origen = Deposito.lock.find(deposito.id)
        existente = AtestacionMonetariaDeposito.find_by(request_key: clave)
        if existente
          raise ErrorOperacion, 'La clave de idempotencia pertenece a otra atestación.' unless existente.deposito_id == origen.id && existente.request_fingerprint == huella
          next existente
        end
        raise ErrorOperacion, 'El depósito está anulado y requiere revisión manual.' unless origen.estado?
        raise ErrorOperacion, 'El depósito ya tiene liquidación o reversa; no admite atestación retroactiva.' if origen.liquidaciones_depositos.exists?
        raise ErrorOperacion, 'El depósito ya tiene una atestación monetaria inmutable.' if origen.atestacion_monetaria
        AtestacionMonetariaDeposito.create!(
          deposito: origen, user: actor, moneda_funcional_id: atributos[:moneda_funcional_id],
          es_moneda_funcional_snapshot: atributos[:es_moneda_funcional_snapshot], divisa_id: atributos[:divisa_id],
          divisa_codigo_snapshot: atributos[:divisa_codigo_snapshot], importe_divisa: atributos[:importe_divisa],
          tasa_aplicada: atributos[:tasa_aplicada], importe_funcional: atributos[:importe_funcional],
          fuente_tasa: atributos[:fuente_tasa], referencia_evidencia: atributos[:referencia_evidencia],
          motivo: atributos[:motivo], atestada_at: Time.current, request_key: clave, request_fingerprint: huella
        )
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    rescue ActiveRecord::RecordNotUnique
      retry
    end
  end
end
