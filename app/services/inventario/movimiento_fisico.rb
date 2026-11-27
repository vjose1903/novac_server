module Inventario
  class MovimientoFisico
    def self.aplicar(movimiento:, operador:, fecha_movimiento:, accion:, padre:)
      res = Response.new

      MovimientosInventario.transaction do
        articulo = Articulo.lock.find_by(id: movimiento["articulo_id"])
        next unless articulo

        tipo_articulo = articulo.tipo_articulo
        next unless articulo.nombre != 'Transporte' && tipo_articulo.tipo != TipoArticuloType.servicio

        nueva_existencia = calcular_existencia(articulo, movimiento, operador)
        nueva_existencia = 0 if vende_sin_inventario?(movimiento, nueva_existencia)
        if operador == '-' && nueva_existencia < 0
          res.add_msg("Cantidad introducida para el articulo << #{articulo.nombre.titleize} >> excede la cantidad disponible en inventario. ")
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        registro = construir_movimiento(movimiento, operador, fecha_movimiento, accion, padre)
        registro.save!

        articulo.existencia = nueva_existencia
        unless articulo.save
          res.add_msgs(articulo.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end
      end

      res
    end

    def self.calcular_existencia(articulo, movimiento, operador)
      cantidad = movimiento["cantidad_en_unidades"].to_f
      operador == "+" ? articulo.existencia + cantidad : articulo.existencia - cantidad
    end
    private_class_method :calcular_existencia

    def self.vende_sin_inventario?(movimiento, existencia)
      existencia < 0 && movimiento['vende_sin_inventario'].present? && movimiento['vende_sin_inventario']
    end
    private_class_method :vende_sin_inventario?

    def self.construir_movimiento(movimiento, operador, fecha_movimiento, accion, padre)
      MovimientosInventario.new(
        user_id: get_current_user["id"],
        articulo_id: movimiento["articulo_id"],
        cantidad: movimiento["cantidad"],
        cantidad_en_unidades: movimiento["cantidad_en_unidades"],
        accion: OperadoresMovimiento.return_tipo(operador),
        motivo: motivo(operador, fecha_movimiento, accion, padre, movimiento),
        medida: movimiento["medida"] || movimiento["unidad"],
        tipo_salida: accion == 'movimiento' ? movimiento['tipo_salida'] : nil
      )
    end
    private_class_method :construir_movimiento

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
