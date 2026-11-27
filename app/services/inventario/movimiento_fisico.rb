require 'bigdecimal'

module Inventario
  class MovimientoFisico
    PRECISION_CANTIDAD = 12
    LIMITE_CANTIDAD = BigDecimal('1000000000000000000')

    class Error < StandardError; end

    def self.aplicar(movimiento:, operador:, fecha_movimiento:, accion:, padre:, origen: nil, detalle_origen: nil,
                     reversa_de: nil, evento: nil, request_key: nil, request_fingerprint: nil,
                     vende_sin_inventario: nil)
      respuesta = Response.new
      cantidad = reversa_de ? normalizar_cantidad(reversa_de.cantidad_en_unidades) : normalizar_cantidad(movimiento['cantidad_en_unidades'])
      raise Error, 'Debe indicar una huella de contenido para la clave de idempotencia.' if request_key.present? && request_fingerprint.blank?
      movimiento_atributos = if movimiento.respond_to?(:attributes)
        movimiento.attributes.deep_stringify_keys
      elsif movimiento.respond_to?(:to_unsafe_h)
        movimiento.to_unsafe_h.deep_stringify_keys
      else
        movimiento.to_h.deep_stringify_keys
      end
      movimiento_atributos['vende_sin_inventario'] = vende_sin_inventario unless vende_sin_inventario.nil?
      movimiento_atributos['cantidad_en_unidades'] = cantidad

      MovimientosInventario.transaction do
        Inventario::Ledger.lock!
        if request_key.present? && (existente = MovimientosInventario.lock.find_by(request_key: request_key))
          Inventario::Idempotency.resolve!(existente, request_fingerprint)
          respuesta.set_data(existente)
          next
        end
        if reversa_de && reversa_de.reversa.present?
          raise Error, 'El movimiento de inventario ya fue revertido.'
        end
        articulo = Articulo.lock.find_by(id: movimiento['articulo_id'])
        # A compensating event reverses a movement that was already applied.
        # Its validity comes from the source event, even if the article was
        # later reclassified as a service/transport item.
        next unless articulo && (inventariable?(articulo) || reversa_de.present?)
        next if cantidad.zero? && request_key.blank? && reversa_de.nil?

        aplicar_bajo_lock!(
          articulo: articulo,
          movimiento: movimiento_atributos.merge('cantidad_en_unidades' => cantidad),
          cantidad: cantidad,
          operador: operador,
          fecha_movimiento: fecha_movimiento,
          accion: accion,
          padre: padre,
          respuesta: respuesta,
          origen: origen,
          detalle_origen: detalle_origen,
          reversa_de: reversa_de,
          evento: evento,
          request_key: request_key,
          request_fingerprint: request_fingerprint
        )
      end

      respuesta
    rescue Error, ArgumentError, TypeError, Inventario::Idempotency::Conflict => error
      respuesta ||= Response.new
      respuesta.add_msg(error.message.presence || 'La cantidad del movimiento no es válida.')
      respuesta.set_status(HTTP_STATUS_CODE[:conflict])
      respuesta
    end

    # Replaces an absolute stock count while recording only its delta. The ledger
    # advisory lock is shared with opening approval and ordinary stock movements.
    def self.sincronizar_existencia!(articulo:, existencia_objetivo:, fecha_movimiento:, accion:, padre:, motivo:,
                                     origen: nil, detalle_origen: nil, evento: nil, request_key: nil,
                                     request_fingerprint: nil)
      respuesta = Response.new
      objetivo = normalizar_cantidad(existencia_objetivo)

      MovimientosInventario.transaction do
        Inventario::Ledger.lock!
        articulo_bloqueado = Articulo.lock.find_by(id: articulo.id)
        raise Error, 'El artículo ya no existe.' unless articulo_bloqueado
        next unless inventariable?(articulo_bloqueado)

        actual = normalizar_cantidad(articulo_bloqueado.existencia || 0)
        delta = calcular_delta(actual, objetivo)
        # A zero difference is a valid synchronization; it does not create a
        # zero-quantity history row or touch articulo.updated_at.
        next if delta.zero? && request_key.blank?

        operador = delta.positive? ? '+' : '-'
        cantidad = delta.abs
        movimiento = {
          'articulo_id' => articulo_bloqueado.id,
          'cantidad_en_unidades' => cantidad,
          'cantidad' => cantidad,
          'medida' => articulo_bloqueado.medida || 'Unidad',
          'motivo' => motivo
        }

        aplicar_bajo_lock!(
          articulo: articulo_bloqueado,
          movimiento: movimiento,
          cantidad: cantidad,
          operador: operador,
          fecha_movimiento: fecha_movimiento,
          accion: accion,
          padre: padre,
          respuesta: respuesta,
          origen: origen,
          detalle_origen: detalle_origen,
          reversa_de: nil,
          evento: evento,
          request_key: request_key,
          request_fingerprint: request_fingerprint
        )
      end

      respuesta
    rescue Error, ArgumentError, TypeError, Inventario::Idempotency::Conflict => error
      respuesta ||= Response.new
      respuesta.add_msg(error.message.presence || 'La cantidad del movimiento no es válida.')
      respuesta.set_status(HTTP_STATUS_CODE[:conflict])
      respuesta
    end

    def self.normalizar_cantidad(value)
      raise Error, 'La cantidad del movimiento es obligatoria.' if value.nil? || value.to_s.strip.empty?

      begin
        cantidad = BigDecimal(value.to_s)
      rescue ArgumentError
        raise Error, 'La cantidad del movimiento debe ser un decimal válido.'
      end
      raise Error, 'La cantidad del movimiento debe ser un número finito no negativo.' unless cantidad.finite? && cantidad >= 0

      cantidad = cantidad.round(PRECISION_CANTIDAD, BigDecimal::ROUND_HALF_UP)
      raise Error, "La cantidad del movimiento excede el rango NUMERIC(30,#{PRECISION_CANTIDAD})." if cantidad >= LIMITE_CANTIDAD

      cantidad
    end

    def self.cantidad_normalizada(value)
      normalizar_cantidad(value)
    end

    def self.calcular_delta(existencia_actual, existencia_objetivo)
      normalizar_cantidad(existencia_objetivo) - normalizar_cantidad(existencia_actual)
    end
    private_class_method :normalizar_cantidad

    def self.calcular_existencia(articulo, movimiento, operador)
      cantidad = normalizar_cantidad(movimiento['cantidad_en_unidades'])
      existencia = normalizar_cantidad(articulo.existencia || 0)
      nueva_existencia = operador == '+' ? existencia + cantidad : existencia - cantidad
      if nueva_existencia >= LIMITE_CANTIDAD
        raise Error, "La existencia resultante excede el rango NUMERIC(30,#{PRECISION_CANTIDAD})."
      end

      nueva_existencia
    end
    private_class_method :calcular_existencia

    def self.vende_sin_inventario?(movimiento, existencia)
      existencia < 0 && ActiveModel::Type::Boolean.new.cast(movimiento['vende_sin_inventario'])
    end
    private_class_method :vende_sin_inventario?

    def self.inventariable?(articulo)
      articulo.nombre != 'Transporte' && articulo.tipo_articulo.tipo != TipoArticuloType.servicio
    end
    private_class_method :inventariable?

    def self.aplicar_bajo_lock!(articulo:, movimiento:, cantidad:, operador:, fecha_movimiento:, accion:, padre:, respuesta:,
                                origen:, detalle_origen:, reversa_de:, evento:, request_key:, request_fingerprint:)
      existencia_anterior = normalizar_cantidad(articulo.existencia || 0)
      nueva_existencia = calcular_existencia(articulo, movimiento, operador)
      nueva_existencia = BigDecimal('0') if vende_sin_inventario?(movimiento, nueva_existencia)
      cantidad_aplicada = (nueva_existencia - existencia_anterior).abs
      if operador == '-' && nueva_existencia < 0
        respuesta.add_msg("Cantidad introducida para el articulo << #{articulo.nombre.titleize} >> excede la cantidad disponible en inventario. ")
        respuesta.set_status(HTTP_STATUS_CODE[:conflict])
        raise ActiveRecord::Rollback
      end

      registro = construir_movimiento(
        movimiento.merge('cantidad_en_unidades' => cantidad_aplicada), operador, fecha_movimiento, accion, padre, cantidad_aplicada,
        origen: origen, detalle_origen: detalle_origen, reversa_de: reversa_de,
        evento: evento, request_key: request_key, request_fingerprint: request_fingerprint
      )
      registro.save!

      if accion == 'movimiento' && padre.nil? && origen.nil?
        registro.origen_type = 'MovimientosInventario'
        registro.origen_id = registro.id
        registro.origen_snapshot = {
          'id' => registro.id,
          'evento' => evento || 'ajuste_manual',
          'articulo_id' => registro.articulo_id,
          'cantidad_en_unidades' => registro.cantidad_en_unidades&.to_s('F'),
          'accion' => registro.accion,
          'motivo' => registro.motivo,
          'fecha_efectiva' => registro.fecha_efectiva&.iso8601
        }
        registro.save!
      end

      articulo.existencia = nueva_existencia
      unless nueva_existencia == existencia_anterior || articulo.save
        respuesta.add_msgs(articulo.errors.to_a)
        respuesta.set_status(HTTP_STATUS_CODE[:conflict])
        raise ActiveRecord::Rollback
      end
      respuesta.set_data(registro)
    end
    private_class_method :aplicar_bajo_lock!

    def self.construir_movimiento(movimiento, operador, fecha_movimiento, accion, padre, cantidad,
                                  origen:, detalle_origen:, reversa_de:, evento:, request_key:, request_fingerprint:)
      MovimientosInventario.new(
        user_id: get_current_user['id'],
        articulo_id: movimiento['articulo_id'],
        cantidad: movimiento['cantidad'],
        cantidad_en_unidades: cantidad,
        accion: OperadoresMovimiento.return_tipo(operador),
        motivo: motivo(operador, fecha_movimiento, accion, padre, movimiento),
        medida: movimiento['medida'] || movimiento['unidad'],
        tipo_salida: accion == 'movimiento' ? movimiento['tipo_salida'] : nil,
        origen: origen || (padre if padre.respond_to?(:persisted?) && padre.persisted?),
        origen_snapshot: snapshot_origen(origen || (padre if padre.respond_to?(:persisted?) && padre.persisted?)),
        origen_detalle: detalle_origen || (movimiento if movimiento.respond_to?(:persisted?) && movimiento.persisted?),
        origen_detalle_snapshot: snapshot_origen_detalle(detalle_origen || (movimiento if movimiento.respond_to?(:persisted?) && movimiento.persisted?)),
        reversa_de: reversa_de,
        fecha_efectiva: fecha_movimiento,
        evento: evento || accion,
        request_key: request_key,
        request_fingerprint: request_fingerprint
      )
    end
    private_class_method :construir_movimiento

    def self.snapshot_origen_detalle(detalle)
      return nil unless detalle.respond_to?(:persisted?) && detalle.persisted?

      detalle.attributes
    end
    private_class_method :snapshot_origen_detalle

    def self.snapshot_origen(origen)
      return nil unless origen.respond_to?(:persisted?) && origen.persisted?

      campos = %w[id tipo tipo_factura_id numero_comprobante serie fecha_equivalente cliente_id suplidor_id
                  is_adelantada evento_salida_factura_adelantada pre_factura]
      origen.attributes.slice(*campos).compact
    end
    private_class_method :snapshot_origen

    def self.motivo(operador, fecha_movimiento, accion, padre, movimiento)
      if accion.include?('nota')
        return "#{operador == '+' ? 'Entrada' : 'Salida'} de mercancia por la #{accion.split('_').join(' ')} con el ncf: #{padre['numero_comprobante']} de la fecha #{fecha_movimiento}"
      end
      if accion == 'factura'
        return "#{operador == '+' ? 'Compra' : 'Venta'} de mercancia en la factura con el ncf: #{padre['numero_comprobante']} de la fecha #{fecha_movimiento}"
      end
      return "Salida de mercancia en el conduce con el número: #{padre['numero_conduce']} de la fecha #{fecha_movimiento}" if accion == 'conduce'
      return movimiento['motivo'] if accion == 'movimiento'

      ''
    end
    private_class_method :motivo
  end
end
