module Contabilidad
  class SolicitudesRecibosPendientes
    class Error < StandardError; end

    CABECERA = %w[cliente_id tipo_factura_id bruto mora total forma_pago metodos_de_pago devuelta fecha_calculo
      usa_mora estado detalle_recibos fecha_esperada_fx empresa_id].freeze
    DETALLE = %w[cabecera_factura_id deposito mora pago_total modo_mora mora_aplicable porcentaje_mora balance_esperado].freeze

    def self.payload!(params)
      raise Error, 'La clave de reproceso solo se admite para un recibo nuevo.' if params[:id].present?
      p = Inventario::Idempotency.payload_from(params)
      detalles = p['detalle_recibos']
      pagos = p['metodos_de_pago']
      unless p['id'].blank? && p['cheques_recibidos'].blank? && p['distribuciones_fx'].blank? &&
          detalles.is_a?(Array) && detalles.any? && detalles.all? { |d| d.is_a?(Hash) && d['id'].blank? } &&
          pagos.is_a?(Array) && pagos.one? && pagos.first.is_a?(Hash) && pagos.first['forma_pago'] == 'Efectivo' &&
          %w[divisa_id tasa_aplicada tasa_cambio_id cuenta_bancaria_id].none? { |k| pagos.first[k].present? }
        raise Error, 'El reproceso con clave solo admite recibos nuevos en efectivo local sin cheques ni divisas.'
      end
      ids = detalles.map { |d| CobroValidator.entero_estricto(d['cabecera_factura_id']) }
      principal = Divisa.where(estado: true, is_principal: true).pluck(:id)
      monedas = CabeceraFactura.where(id: ids).pluck(:divisa_id)
      raise Error, 'El recibo requiere facturas verificables en moneda funcional.' unless
        ids.none?(&:nil?) && ids.uniq.size == ids.size && principal.one? && monedas.size == ids.size && monedas.all? { |id| id == principal.first }
      limpio = p.slice(*CABECERA)
      limpio['detalle_recibos'] = detalles.map { |d| d.slice(*DETALLE) }
      limpio['metodos_de_pago'] = pagos.map { |m| m.slice('forma_pago', 'monto') }
      limpio
    end

    def crear!(params:, actor:)
      clave = Inventario::Idempotency.key_from(params)
      payload = self.class.payload!(params)
      huella = Inventario::Idempotency.fingerprint(payload.merge('actor_id' => actor.id))
      ejecutar!(clave: clave, payload: payload, huella: huella, actor: actor)
    rescue Error, Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => e
      Response.new.tap { |r| r.add_msg(e.message); r.set_status(HTTP_STATUS_CODE[:conflict]) }
    end

    def reprocesar!(id:, actor:)
      solicitud = SolicitudContablePendiente.find_by!(id: id, tipo_origen: 'recibo')
      original = solicitud.usuario
      autorizado = original&.estado? && original.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
        .where(permisos: { descripcion: 'recibo_ingreso' }, acciones: { descripcion: 'create' }).exists?
      raise Error, 'El usuario original ya no está autorizado para crear recibos.' unless autorizado
      payload = self.class.payload!(solicitud.payload)
      raise Error, 'La solicitud no conserva su huella original.' unless
        Inventario::Idempotency.fingerprint(payload.merge('actor_id' => original.id)) == solicitud.fingerprint
      anterior = Thread.current[:current_user]
      Thread.current[:current_user] = original
      begin
        r = ejecutar!(clave: solicitud.idempotency_key, payload: payload, huella: solicitud.fingerprint,
          actor: original, solicitud: solicitud, operador: actor)
      ensure
        Thread.current[:current_user] = anterior
      end
      raise Error, r.get_msgs.to_a.join(' ') unless r.status_valid
      solicitud.reload.recibos_ingreso
    rescue Error, ActiveRecord::RecordNotFound => e
      if solicitud&.persisted? && actor&.persisted?
        IntentoReprocesoContable.create!(solicitud_contable_pendiente: solicitud, usuario: actor,
          resultado: 'fallido', detalle: e.message[0, 4000])
      end
      raise Error, e.message
    end

    private

    def ejecutar!(clave:, payload:, huella:, actor:, solicitud: nil, operador: nil)
      parametros = ActionController::Parameters.new(payload)
      error_configuracion = MoraConfiguracion.verificar_cobro(parametros, parametros[:empresa_id])
      return error_configuracion if error_configuracion
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("solicitud-contable:#{clave}")
        existente = SolicitudContablePendiente.lock.find_by(idempotency_key: clave)
        if existente
          raise Error, 'La clave ya pertenece a otra solicitud.' unless existente.tipo_origen == 'recibo' && existente.fingerprint == huella
          next respuesta_recibo(existente.recibos_ingreso) if existente.estado == 'resuelta'
          next pendiente(existente) unless solicitud
        end
        raise Error, 'La contabilidad está deshabilitada.' unless system_has_contabilidad == true
        error_contable = nil
        fecha = CajaOperativa.fecha_documento.to_date
        raise Error, 'La fecha operativa cambió; confirme un recibo nuevo.' if existente && existente.fecha != fecha
        params = ActionController::Parameters.new(payload.merge('idempotency_key' => clave, 'fecha_esperada_fx' => fecha.iso8601))
        r = RecibosIngreso.create_update_recibo(params, true, solicitud_controlado: true, configuracion_verificada: true) { |error| error_contable = error }
        if r.status_valid
          recibo = RecibosIngreso.find(r.get_data['recibo'][:id] || r.get_data['recibo']['id'])
          if existente
            existente.update!(estado: 'resuelta', recibos_ingreso: recibo, resuelta_at: Time.current, ultimo_error: nil)
            IntentoReprocesoContable.create!(solicitud_contable_pendiente: existente, usuario: operador, resultado: 'procesado')
          end
          else_response = r
          # Conserva la clave incluso si la primera respuesta se pierde.
          salvo = SolicitudContablePendiente.find_by(idempotency_key: clave)
          unless salvo
            SolicitudContablePendiente.create!(usuario: actor, tipo_origen: 'recibo', idempotency_key: clave,
              fingerprint: huella, payload_fingerprint: Inventario::Idempotency.fingerprint(payload), payload: payload,
              fecha: recibo.fecha_equivalente.to_date, estado: 'resuelta', recibos_ingreso: recibo, resuelta_at: Time.current)
          end
          else_response
        elsif error_contable && !existente
          creada = SolicitudContablePendiente.create!(usuario: actor, tipo_origen: 'recibo', idempotency_key: clave,
            fingerprint: huella, payload_fingerprint: Inventario::Idempotency.fingerprint(payload), payload: payload,
            fecha: fecha, estado: 'pendiente', ultimo_error: error_contable[0, 4000])
          r.add_msg("Solicitud contable ##{creada.id} pendiente de reproceso; el recibo no se registró.")
          r
        else
          r
        end
      end
    end

    def pendiente(solicitud)
      Response.new.tap do |r|
        r.set_status(HTTP_STATUS_CODE[:conflict]); r.add_msg("Solicitud contable ##{solicitud.id} pendiente de reproceso; el recibo no se registró.")
      end
    end

    def respuesta_recibo(recibo)
      Response.new.tap do |r|
        r.set_data('recibo' => RecibosIngresoSerializer.to_hash(recibo, { all: true }))
        r.add_msg('Recibo ya registrado; se devolvió la respuesta original.')
      end
    end
  end
end
