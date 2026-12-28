module Contabilidad
  class SolicitudesContablesPendientes
    class Error < StandardError; end

    CABECERA = %w[FACTURA_DE tipo_factura_id numero_comprobante numero_factura id_documento tipo condicion fecha_equivalente fecha_viaje cliente_id divisa_id estado
      total_factura itbis descuento Bruto balance forma_pago metodos_de_pago detalle_facturas serie is_external
      is_adelantada is_nota is_viaje pre_factura cotizacion tiene_nota vendedor_id fecha_vencimiento fecha_valida
      NoCliente_nombre NoCliente_direccion NoCliente_rnc pagada devuelta costoYgasto].freeze
    DETALLE = %w[articulo_id codigo unidad total cantidad cantidad_en_unidades itbis precio costo descuento_valor
      calcular_saco calcular_itbis calcular_itbis_snapshot detalle_factura_nota is_defectuoso is_devuelto
      retirado retirado_en_venta vende_sin_inventario].freeze
    PAGO = %w[forma_pago monto cuenta_bancaria_id].freeze

    def self.registrar_venta_local!(params:, actor:, error:, fecha:, divisa_id:)
      payload = payload_venta(params)
      return unless payload && actor&.persisted? && fecha && Divisa.exists?(id: divisa_id, is_principal: true, estado: true)
      clave = Inventario::Idempotency.key_from(params, wrapper: :cabecera_factura)
      original = Inventario::Idempotency.payload_from(params, wrapper: :cabecera_factura)
      huella = Inventario::Idempotency.fingerprint(original.merge('actor_id' => actor.id))
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("solicitud-contable:#{clave}")
        next if Inventario::IdempotencyRequest.exists?(entity_type: 'cabecera_factura', action: 'create', idempotency_key: clave)
        solicitud = SolicitudContablePendiente.find_by(idempotency_key: clave)
        if solicitud
          raise Error, 'La clave ya pertenece a otra solicitud.' unless solicitud.fingerprint == huella
          next solicitud
        end
        guardado = payload.merge('idempotency_key' => clave, 'fecha_equivalente' => fecha.iso8601, 'divisa_id' => divisa_id)
        SolicitudContablePendiente.create!(usuario: actor, idempotency_key: clave, fingerprint: huella,
          payload_fingerprint: Inventario::Idempotency.fingerprint(guardado), payload: guardado, fecha: fecha.to_date,
          estado: 'pendiente', ultimo_error: error.to_s[0, 4000])
      end
    rescue Inventario::Idempotency::Error, ArgumentError, KeyError, Error, ActiveRecord::RecordInvalid => e
      Rails.logger.error("No se pudo registrar la solicitud contable pendiente: #{e.class}")
      nil
    end

    def self.payload_venta(params)
      p = Inventario::Idempotency.payload_from(params, wrapper: :cabecera_factura)
      tipo = TipoFactura.find_by(id: p['tipo_factura_id'], serie: SerieFactura.normal,
        key: Contabilidad::AsientosAutomaticos::Previsualizador::TIPOS_VENTA)
      operacion = TipoFactura.find_by(id: p['FACTURA_DE'], serie: SerieFactura.normal,
        key: p['condicion'] == 'Crédito' ? 'venta_credito' : 'venta_contado')
      return unless p['tipo'].to_s.downcase == 'venta' && [nil, 'normal'].include?(p['serie']) &&
        tipo && operacion &&
        (p['divisa_id'].blank? || Divisa.find_by(id: p['divisa_id'], is_principal: true, estado: true)) &&
        !ActiveModel::Type::Boolean.new.cast(p['is_external']) && !ActiveModel::Type::Boolean.new.cast(p['is_adelantada']) &&
        !ActiveModel::Type::Boolean.new.cast(p['is_nota']) && !ActiveModel::Type::Boolean.new.cast(p['is_viaje']) &&
        p['pre_factura'].blank? && p['cotizacion'].blank? && Array(p['movimientos_viaje']).empty? &&
        %w[Crédito Contado].include?(p['condicion']) && p['detalle_facturas'].is_a?(Array) &&
        p['detalle_facturas'].all? { |d| d.is_a?(Hash) && Array(d['asignaciones_conduces']).empty? } &&
        Array(p['metodos_de_pago']).all? { |m| m.is_a?(Hash) } &&
        Array(p['movimientos_viaje']).empty? && p['tasa_manual'].blank? && p['tasa_aplicada'].blank?
      # El formulario incluye propiedades de presentación y objetos de catálogo.
      # Solo se conserva el contrato que consume el escritor de facturas.
      limpio = p.slice(*CABECERA)
      limpio['detalle_facturas'] = p['detalle_facturas'].map { |d| d.slice(*DETALLE) }
      limpio['metodos_de_pago'] = Array(p['metodos_de_pago']).map { |m| m.slice(*PAGO) } if p.key?('metodos_de_pago')
      limpio
    end

    def self.validar_clave!(clave, huella)
      AdvisoryLock.acquire!("solicitud-contable:#{clave}")
      solicitud = SolicitudContablePendiente.find_by(idempotency_key: clave)
      raise Inventario::Idempotency::Conflict, 'La clave ya pertenece a otra solicitud contable.' if solicitud &&
        (solicitud.tipo_origen != 'venta' || solicitud.fingerprint != huella)
      if solicitud&.estado == 'pendiente' && system_has_contabilidad != true
        raise Inventario::Idempotency::Conflict, 'Active la contabilidad antes de resolver esta solicitud pendiente.'
      end
      solicitud
    end

    def self.validar_reproceso!(solicitud, params, actor)
      raise Error, 'La solicitud no pertenece al usuario original.' unless solicitud.usuario_id == actor&.id
      p = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.deep_stringify_keys : params.to_h.deep_stringify_keys
      p.delete('controller'); p.delete('action'); p.delete('format')
      unless solicitud.estado == 'pendiente' && self.payload_venta(p) &&
          Inventario::Idempotency.fingerprint(p) == solicitud.payload_fingerprint
        raise Error, 'El contenido de la solicitud cambió; no se puede reprocesar.'
      end
    end

    def self.resolver!(solicitud, factura_id)
      return unless solicitud&.estado == 'pendiente'
      solicitud.update!(estado: 'resuelta', cabecera_factura_id: factura_id, resuelta_at: Time.current, ultimo_error: nil)
    end

    def reprocesar!(id:, actor:)
      raise Error, 'Se requiere un usuario autorizado.' unless actor&.persisted?
      solicitud = SolicitudContablePendiente.find(id)
      resultado = ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("solicitud-contable:#{solicitud.idempotency_key}")
        solicitud.lock!
        next solicitud.cabecera_factura if solicitud.estado == 'resuelta'
        original = solicitud.usuario
        autorizado = original&.estado? && original.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
          .where(permisos: { descripcion: 'factura_venta' }, acciones: { descripcion: 'create' }).exists?
        raise Error, 'El usuario original ya no está autorizado para crear ventas.' unless autorizado
        payload = solicitud.payload.with_indifferent_access
        self.class.validar_reproceso!(solicitud, payload, original)
        anterior = Thread.current[:current_user]
        begin
          Thread.current[:current_user] = original
          respuesta = CabeceraFactura.create_factura(ActionController::Parameters.new(payload), true,
            encolar_fallo: false, solicitud_reproceso: solicitud)
        ensure
          Thread.current[:current_user] = anterior
        end
        raise Error, respuesta.get_msgs.to_a.join(' ') unless respuesta.status_valid
        factura = CabeceraFactura.find_by!(id: respuesta.get_data[:id] || respuesta.get_data['id'])
        self.class.resolver!(solicitud.reload, factura.id)
        IntentoReprocesoContable.create!(solicitud_contable_pendiente: solicitud, usuario: actor, resultado: 'procesado')
        factura
      end
      resultado
    rescue Error, ActiveRecord::RecordNotFound => error
      if actor&.persisted? && solicitud&.persisted?
        IntentoReprocesoContable.create!(solicitud_contable_pendiente: solicitud, usuario: actor, resultado: 'fallido', detalle: error.message[0, 4000])
      end
      raise Error, error.message
    end
  end
end
