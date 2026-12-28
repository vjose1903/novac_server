require 'digest'
require 'json'

module Contabilidad
  class RechazosChequesRecibidos
    class Error < StandardError; end

    def rechazar!(cheque_id:, fecha_efectiva:, motivo:, evidencia_bancaria:, request_key:, actor:)
      raise Error, 'El circuito de cheques recibidos no está habilitado.' unless ConfiguracionChequesRecibidos.habilitada? &&
        system_has_contabilidad == true
      fecha = Date.iso8601(fecha_efectiva.to_s)
      motivo, evidencia, clave = [motivo, evidencia_bancaria, request_key].map { |v| v.to_s.strip }
      raise Error, 'Se requiere usuario, motivo, evidencia bancaria y clave de solicitud válidos.' unless actor&.persisted? &&
        motivo.length.between?(1, 500) && evidencia.length.between?(1, 500) && clave.length.between?(1, 200)
      huella = Digest::SHA256.hexdigest(JSON.generate([cheque_id.to_s, fecha.iso8601, motivo, evidencia, clave, actor.id]))

      RechazoChequeRecibido.transaction do
        previo = RechazoChequeRecibido.find_by(request_key: clave)
        if previo
          raise Error, 'La clave de rechazo pertenece a otra solicitud.' unless previo.request_fingerprint == huella
          next previo
        end
        cheque = ChequeRecibido.find(cheque_id)
        # La liquidación toma primero este advisory y luego el recibo.
        liquidacion = LiquidacionDeposito.find_by(cheque_recibido_id: cheque.id)
        if liquidacion
          AdvisoryLock.acquire!("#{LiquidacionesDepositos::LOCK_KEY}:#{liquidacion.deposito_id}")
        end
        recibo = RecibosIngreso.lock.find(cheque.recibos_ingreso_id)
        cheque.lock!
        previo = RechazoChequeRecibido.find_by(request_key: clave)
        if previo
          raise Error, 'La clave de rechazo pertenece a otra solicitud.' unless previo.request_fingerprint == huella
          next previo
        end
        raise Error, 'El cheque ya tiene un rechazo registrado.' if RechazoChequeRecibido.exists?(cheque_recibido_id: cheque.id)
        raise Error, 'El recibo del cheque ya fue revertido.' unless recibo.estado? && recibo.reversion_contable.nil?
        actual = LiquidacionDeposito.find_by(cheque_recibido_id: cheque.id)
        raise Error, 'El depósito cambió durante la solicitud. Intente nuevamente.' if actual&.id != liquidacion&.id
        config = ChequesRecibidos.vigente(fecha)
        unless config&.tratamiento_rechazo == 'revertir_cobro'
          raise Error, 'No hay una política vigente que autorice revertir el cobro por rechazo.'
        end
        raise Error, 'La fecha de rechazo no puede preceder al recibo.' if fecha < recibo.fecha_equivalente.to_date
        rev_deposito = if liquidacion
          if liquidacion.revertida?
            raise Error, 'La reversa bancaria es posterior a la fecha de rechazo.' if liquidacion.reversion.fecha_efectiva > fecha
            liquidacion.reversion
          else
            raise Error, 'La fecha de rechazo precede al depósito.' if fecha < liquidacion.fecha_liquidacion
            LiquidacionesDepositos.new.revertir!(deposito: liquidacion.deposito, liquidacion_id: liquidacion.id,
              motivo: motivo, evidencia_reverso_bancario: evidencia, request_key: "rechazo-cheque-deposito:#{huella}",
              actor: actor, fecha_efectiva: fecha)
          end
        end
        rev_recibo = AsientosAutomaticos::ReversorRecibo.new.revertir!(recibo_id: recibo.id, tipo: 'by_id',
          fecha_efectiva: fecha, motivo: motivo, request_key: "rechazo-cheque-recibo:#{huella}", actor: actor)
        RechazoChequeRecibido.create!(cheque_recibido: cheque, configuracion_cheques_recibidos: config,
          reversion_recibo_ingreso: rev_recibo, reversion_liquidacion_deposito: rev_deposito, user: actor,
          fecha_efectiva: fecha, motivo: motivo, evidencia_bancaria: evidencia, tratamiento_snapshot: config.tratamiento_rechazo,
          request_key: clave, request_fingerprint: huella)
      end
    rescue Date::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique,
      LiquidacionesDepositos::ErrorOperacion, AsientosAutomaticos::ReversorRecibo::Error => error
      raise Error, error.message
    end
  end
end
