require 'bigdecimal'

module Inventario
  class MovimientoFisico
    PRECISION_CANTIDAD = 12
    LIMITE_CANTIDAD = BigDecimal('1000000000000000000')

    class Error < StandardError; end

    def self.aplicar(movimiento:, operador:, fecha_movimiento:, accion:, padre:, origen: nil, detalle_origen: nil,
                     actor: nil,
                     reversa_de: nil, evento: nil, request_key: nil, request_fingerprint: nil,
                     vende_sin_inventario: nil, reversion_asignacion_regularizacion_faltante: nil,
                     asignacion_faltante_nota_credito: nil)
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
      if evento == 'regularizacion_faltante' && !(AsignacionRegularizacionFaltante::REGULARIZACION_FALTANTES_HABILITADA &&
          Thread.current[AsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true)
        raise Error, 'La salida física de regularización de faltantes sigue cerrada.'
      end
      if evento == 'regularizacion_faltante_reversa_parcial' && !(ReversionAsignacionRegularizacionFaltante::HABILITADA &&
          Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true &&
          Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY] == true)
        raise Error, 'La reversa física parcial de una regularización sigue cerrada.'
      end
      if evento == 'regularizacion_faltante_reversa' && !(PoliticaFaltantes::HABILITADA &&
          Thread.current[ReversorFaltantesCompra::CONTEXTO] == true)
        raise Error, 'La reversa física de regularización requiere el flujo interno de compra.'
      end
      if evento == AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO &&
          !(AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA &&
            Thread.current[AsignacionFaltanteNotaCredito::CONTEXTO_OPERATIVO_KEY] == true &&
            Thread.current[AsignacionFaltanteNotaCredito::LOCK_GLOBAL_KEY] == true)
        raise Error, 'La asignación física de una regularización a NC sigue cerrada.'
      end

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
        validar_entrada_post_apertura!(
          articulo: articulo, movimiento: movimiento, operador: operador, origen: origen,
          detalle_origen: detalle_origen, evento: evento, reversa_de: reversa_de, fecha_movimiento: fecha_movimiento,
          reversion_parcial: reversion_asignacion_regularizacion_faltante,
          asignacion_nc: asignacion_faltante_nota_credito
        )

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
          actor: actor,
          reversa_de: reversa_de,
          reversion_asignacion_regularizacion_faltante: reversion_asignacion_regularizacion_faltante,
          asignacion_faltante_nota_credito: asignacion_faltante_nota_credito,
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
        validar_entrada_post_apertura!(
          articulo: articulo_bloqueado, movimiento: {}, operador: operador, origen: origen,
          detalle_origen: detalle_origen, evento: evento, reversa_de: nil, fecha_movimiento: fecha_movimiento
        )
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
          actor: nil,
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

    def self.capturar_faltante_permitido?(origen, detalle, articulo, evento, fecha)
      evento == 'factura_salida' && origen.is_a?(CabeceraFactura) && detalle.is_a?(DetalleFactura) &&
        detalle.persisted? && detalle.cabecera_factura_id == origen.id && detalle.articulo_id == articulo.id &&
        origen.fecha_equivalente&.to_date == fecha.to_date && PoliticaFaltantes.captura_permitida?(origen)
    end
    private_class_method :capturar_faltante_permitido?

    def self.inventariable?(articulo)
      articulo.nombre != 'Transporte' && articulo.tipo_articulo.tipo != TipoArticuloType.servicio
    end

    def self.validar_entrada_post_apertura!(articulo:, movimiento:, operador:, origen:, detalle_origen:, evento:, reversa_de:, fecha_movimiento:,
      reversion_parcial: nil, asignacion_nc: nil)
      if evento == 'recepcion_compra' || evento == 'recepcion_compra_reversa'
        detalle = detalle_origen
        original_wac = if origen.is_a?(RecepcionCompra) && detalle.is_a?(RecepcionCompraDetalle)
          MovimientoInventarioValorizado.find_by(origen: origen, origen_detalle: detalle, tipo: 'recepcion_compra', articulo: articulo)
        end
        consistente = origen.is_a?(RecepcionCompra) && detalle.is_a?(RecepcionCompraDetalle) &&
          detalle.recepcion_compra_id == origen.id && detalle.articulo_id == articulo.id &&
          detalle.cantidad_base.to_d == movimiento['cantidad_en_unidades'].to_d &&
          (evento == 'recepcion_compra' ? (operador == '+' && reversa_de.nil? && original_wac.present? && original_wac.reverso.blank?) :
            (operador == '-' && ReversionRecepcionCompra.exists?(recepcion_compra_id: origen.id) && reversa_de&.evento == 'recepcion_compra' &&
              reversa_de.origen == origen && reversa_de.origen_detalle == detalle && reversa_de.articulo_id == articulo.id &&
              reversa_de.cantidad_en_unidades.to_d == detalle.cantidad_base.to_d && original_wac&.reverso.present? &&
              fecha_movimiento.to_date >= reversa_de.fecha_efectiva.to_date))
        raise Error, 'El movimiento físico no coincide con la recepción valorizada o su reversa.' unless consistente
        return
      end
      apertura = AperturaInventario.find_by(estado: 'aprobada')
      return unless apertura&.aprobada_at && articulo.created_at && articulo.created_at > apertura.aprobada_at

      if reversa_de.present?
        if origen.is_a?(AjusteInventario) && evento == 'reversa_ajuste_inventario'
          ajuste = origen
          original_wac = MovimientoInventarioValorizado.find_by(
            origen: ajuste, articulo_id: articulo.id, tipo: 'ajuste_inventario'
          )
          consistente = detalle_origen == origen && ajuste.reversion.present? &&
            reversa_de.origen == ajuste && reversa_de.articulo_id == articulo.id &&
            reversa_de.evento == 'ajuste_inventario' &&
            reversa_de.cantidad_en_unidades.to_d == movimiento['cantidad_en_unidades'].to_d &&
            OperadoresMovimiento.return_operador(reversa_de.accion) != operador &&
            original_wac&.reverso&.tipo == 'reversa' && fecha_movimiento.to_date >= reversa_de.fecha_efectiva.to_date
          raise Error, 'La reversa física no coincide con el ajuste valorizado.' unless consistente
          return
        end
        reversa_de_compra_valorizada = reversa_de.evento == 'factura_entrada' &&
          OperadoresMovimiento.return_operador(reversa_de.accion) == '+' &&
          MovimientoInventarioValorizado.where(
            articulo_id: articulo.id, tipo: 'compra', direccion: 'entrada',
            origen_type: reversa_de.origen_type, origen_id: reversa_de.origen_id,
            origen_detalle_type: reversa_de.origen_detalle_type, origen_detalle_id: reversa_de.origen_detalle_id
          ).exists?
        reversa_de_ajuste_valorizado = reversa_de.evento == 'ajuste_existencia_inicial' &&
          OperadoresMovimiento.return_operador(reversa_de.accion) == '+' &&
          MovimientoInventarioValorizado.where(
            articulo_id: articulo.id, tipo: 'ajuste_inicial', direccion: 'entrada',
            origen_type: reversa_de.origen_type, origen_id: reversa_de.origen_id,
            origen_detalle_type: reversa_de.origen_detalle_type, origen_detalle_id: reversa_de.origen_detalle_id
          ).exists?
        reversa_regularizacion_faltante = if reversa_de.evento == 'regularizacion_faltante' &&
            evento == 'regularizacion_faltante_reversa' && operador == '+' &&
            Thread.current[ReversorFaltantesCompra::CONTEXTO] == true &&
            OperadoresMovimiento.return_operador(reversa_de.accion) == '-'
          asignaciones = AsignacionRegularizacionFaltante.where(
            tipo: 'regularizacion', movimiento_fisico_id: reversa_de.id
          ).includes(:movimiento_wac, :reversa).lock.to_a
          asignaciones.one? && asignaciones.first.reversa.blank? &&
            asignaciones.first.movimiento_wac&.reverso&.reversa_de_id == asignaciones.first.movimiento_wac_id &&
            origen.is_a?(CabeceraFactura) && detalle_origen.is_a?(DetalleFactura) &&
            reversa_de.origen == origen && reversa_de.origen_detalle == detalle_origen &&
            detalle_origen.cabecera_factura_id == origen.id && detalle_origen.articulo_id == articulo.id &&
            reversa_de.cantidad_en_unidades.to_d == movimiento['cantidad_en_unidades'].to_d &&
            fecha_movimiento.to_date >= reversa_de.fecha_efectiva.to_date
        else
          false
        end
        reversa_cubierto_nc = if reversa_de.evento == 'nota_credito_devolucion' &&
            OperadoresMovimiento.return_operador(reversa_de.accion) == '+' && evento == 'nota_credito_anulacion' &&
            operador == '-' && origen.is_a?(Nota) && detalle_origen.is_a?(DetalleFacturaNota) &&
            Thread.current[Inventario::AnuladorNotaConFaltantes::CONTEXTO_OPERATIVO_KEY] == true &&
            Thread.current[Inventario::AnuladorNotaConFaltantes::LOCK_GLOBAL_KEY] == true
          asignaciones = AsignacionFaltanteNotaCredito.where(tipo: 'asignacion', segmento: 'cubierto_wac',
            movimiento_fisico_id: reversa_de.id).includes(:movimiento_wac, :nota, :detalle_factura_nota).lock.to_a
          asignacion = asignaciones.one? ? asignaciones.first : nil
          reversal_posting = ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta_reversion',
            origen_type: 'Nota', origen_id: origen.id, revision: 1, estado: 'procesada')
          asignacion&.estado == 'sellada' && asignacion.nota_id == origen.id &&
            asignacion.detalle_factura_nota_id == detalle_origen.id && asignacion.faltante_inventario_valorizado&.articulo_id == articulo.id &&
            asignacion.movimiento_wac&.tipo == 'devolucion_venta' && asignacion.movimiento_wac.direccion == 'entrada' &&
            asignacion.movimiento_wac.reverso.blank? && asignacion.movimiento_wac.articulo_id == articulo.id &&
            asignacion.movimiento_wac.cantidad_base.to_d == asignacion.cantidad_base.to_d &&
            asignacion.movimiento_fisico_id == reversa_de.id && reversa_de.reversa.blank? &&
            reversa_de.origen_type == Nota.name && reversa_de.origen_id == origen.id &&
            reversa_de.origen_detalle_type == DetalleFacturaNota.name && reversa_de.origen_detalle_id == detalle_origen.id &&
            detalle_origen.articulo_id == articulo.id && reversa_de.cantidad_en_unidades.to_d == movimiento['cantidad_en_unidades'].to_d &&
            fecha_movimiento.to_date >= reversa_de.fecha_efectiva.to_date &&
            (asignacion.contabilidad_habilitada_snapshot == false ||
              (reversal_posting&.procesada_historicamente? &&
                ReversionAsignacionRegularizacionFaltante.posting_reversa_nota_exacta?(asignacion, reversal_posting)))
        else
          false
        end
        reversa_devolucion_compra_nc = reversa_de.evento == 'nota_credito_compra_devolucion' &&
          evento == 'nota_credito_compra_reversa' && OperadoresMovimiento.return_operador(reversa_de.accion) == '-' &&
          origen.is_a?(NotaCreditoCompra) && detalle_origen.is_a?(DetalleNotaCreditoCompra) &&
          reversa_de.origen_id.to_s == origen.id.to_s && reversa_de.origen_detalle_id.to_s == detalle_origen.id.to_s &&
          reversa_de.articulo_id == articulo.id && reversa_de.cantidad_en_unidades.to_d == movimiento['cantidad_en_unidades'].to_d &&
          detalle_origen.movimiento_wac_devolucion&.reverso&.tipo == 'reversa'
        return if reversa_de_compra_valorizada || reversa_de_ajuste_valorizado || reversa_regularizacion_faltante || reversa_cubierto_nc || reversa_devolucion_compra_nc

        raise Error, 'No se puede revertir el movimiento físico: el artículo posterior a la apertura requiere una reversa valorizada vinculada a su compra o ajuste aprobado.'
      end

      detalle = detalle_origen || (movimiento if movimiento.respond_to?(:persisted?))
      ajuste_ordinario = evento == 'ajuste_inventario' && origen.is_a?(AjusteInventario) &&
        origen.estado == 'aprobada' && origen.articulo_id == articulo.id && detalle == origen &&
        operador == (origen.diferencia.positive? ? '+' : '-') &&
        movimiento['cantidad_en_unidades'].to_d == origen.diferencia.abs &&
        MovimientoInventarioValorizado.exists?(origen: origen, articulo_id: articulo.id, tipo: 'ajuste_inventario')
      return if ajuste_ordinario
      compra_inicial = operador == '+' && evento == 'factura_entrada' && origen.is_a?(CabeceraFactura) &&
        origen.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
        detalle.is_a?(DetalleFactura) && detalle.cabecera_factura_id == origen.id && detalle.articulo_id == articulo.id
      regularizacion_compra = operador == '-' && evento == 'regularizacion_faltante' &&
        AsignacionRegularizacionFaltante::REGULARIZACION_FALTANTES_HABILITADA &&
        Thread.current[AsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true &&
        origen.is_a?(CabeceraFactura) && origen.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
        detalle.is_a?(DetalleFactura) && detalle.cabecera_factura_id == origen.id && detalle.articulo_id == articulo.id &&
        ::FuenteAsientoInventarioCompra.exists?(cabecera_factura_id: origen.id, detalle_factura_id: detalle.id, articulo_id: articulo.id)
      ajuste_inicial = operador == '+' && evento == 'ajuste_existencia_inicial' &&
        origen.is_a?(AjusteExistenciaInicial) && origen.estado == 'aprobada' &&
        origen.articulo_id == articulo.id && detalle.is_a?(AjusteExistenciaInicial) && detalle.id == origen.id
      asignacion_regularizada_nc = evento == AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO &&
        operador == '+' && AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA &&
        Thread.current[AsignacionFaltanteNotaCredito::CONTEXTO_OPERATIVO_KEY] == true &&
        Thread.current[AsignacionFaltanteNotaCredito::LOCK_GLOBAL_KEY] == true &&
        asignacion_nc&.persisted? && asignacion_nc.estado == 'pendiente' && asignacion_nc.segmento == 'regularizado' &&
        asignacion_nc.nota_id == origen&.id && asignacion_nc.detalle_factura_nota_id == detalle&.id &&
        asignacion_nc.faltante_inventario_valorizado&.articulo_id == articulo.id &&
        origen.is_a?(Nota) && detalle.is_a?(DetalleFacturaNota) && detalle.articulo_id == articulo.id
      devolucion_compra_nc = operador == '-' && evento == 'nota_credito_compra_devolucion' &&
        origen.is_a?(NotaCreditoCompra) && detalle.is_a?(DetalleNotaCreditoCompra) &&
        detalle.nota_credito_compra_id == origen.id && detalle.articulo_id == articulo.id &&
        detalle.movimiento_wac_devolucion&.tipo == 'devolucion_compra' &&
        detalle.movimiento_wac_devolucion.reverso.blank?
      transferencia_produccion = origen.is_a?(Produccion) &&
        evento.in?(%w[produccion_consumo produccion_entrada]) &&
        MovimientoInventarioValorizado.exists?(
          origen_type: Produccion.name, origen_id: origen.id,
          origen_detalle_type: detalle.class.name, origen_detalle_id: detalle.id,
          articulo_id: articulo.id, tipo: 'transferencia_produccion',
          direccion: operador == '+' ? 'entrada' : 'salida',
          cantidad_base: movimiento['cantidad_en_unidades'],
          fecha_efectiva: Date.parse(fecha_movimiento.to_s).all_day
        )
      direccion_wac_origen = OperadoresMovimiento.return_operador(reversa_de&.accion) == '+' ? 'entrada' : 'salida'
      movimientos_wac_origen = MovimientoInventarioValorizado.where(
        origen_type: Produccion.name, origen_id: origen&.id,
        origen_detalle_type: detalle.class.name, origen_detalle_id: detalle.id,
        articulo_id: articulo.id, tipo: 'transferencia_produccion', direccion: direccion_wac_origen,
        cantidad_base: reversa_de&.cantidad_en_unidades
      ).lock.to_a.select { |fila| fila.fecha_efectiva.to_date == reversa_de&.fecha_efectiva&.to_date } if reversa_de.present?
      movimiento_wac_origen = movimientos_wac_origen&.one? ? movimientos_wac_origen.first : nil
      transferencia_produccion_revertida = reversa_de.present? &&
        reversa_de.origen_type == Produccion.name && reversa_de.origen_id == origen&.id &&
        reversa_de.origen_detalle_type == detalle.class.name && reversa_de.origen_detalle_id == detalle.id &&
        movimiento_wac_origen&.reverso.present?
      reversa_regularizacion_parcial = evento == 'regularizacion_faltante_reversa_parcial' &&
        reversion_parcial&.persisted? && reversion_parcial.estado == 'pendiente' &&
        ReversionAsignacionRegularizacionFaltante::HABILITADA &&
        Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true &&
        Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY] == true &&
        origen.is_a?(Nota) && detalle_origen.is_a?(DetalleFacturaNota) &&
        reversion_parcial.asignacion_faltante_nota_credito&.nota_id == origen.id &&
        reversion_parcial.asignacion_faltante_nota_credito&.detalle_factura_nota_id == detalle_origen.id &&
        reversion_parcial.asignacion_regularizacion_faltante&.faltante_inventario_valorizado&.articulo_id == articulo.id &&
        reversion_parcial.asignacion_faltante_nota_credito&.movimiento_fisico&.persisted? &&
        reversion_parcial.asignacion_faltante_nota_credito.movimiento_fisico.evento == AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO &&
        OperadoresMovimiento.return_operador(reversion_parcial.asignacion_faltante_nota_credito.movimiento_fisico.accion) == '+' &&
        reversion_parcial.asignacion_faltante_nota_credito.movimiento_fisico.reversa.blank? &&
        reversion_parcial.asignacion_faltante_nota_credito.movimiento_fisico.cantidad_en_unidades.to_d == movimiento['cantidad_en_unidades'].to_d &&
        reversion_parcial.asignacion_faltante_nota_credito.movimiento_wac&.persisted? &&
        reversion_parcial.asignacion_faltante_nota_credito.movimiento_wac.tipo == AsignacionFaltanteNotaCredito::TIPO_WAC_REGULARIZADO &&
        reversion_parcial.asignacion_faltante_nota_credito.movimiento_wac.reverso.blank? &&
        detalle_origen.articulo_id == articulo.id && operador == '-' && reversa_de.nil?
      return if compra_inicial || ajuste_inicial || transferencia_produccion || transferencia_produccion_revertida ||
        regularizacion_compra || reversa_regularizacion_parcial || asignacion_regularizada_nc || devolucion_compra_nc

      raise Error, 'Los artículos creados después de la apertura solo admiten movimientos con una fuente valorizada autorizada.'
    end
    private_class_method :validar_entrada_post_apertura!

    def self.aplicar_bajo_lock!(articulo:, movimiento:, cantidad:, operador:, fecha_movimiento:, accion:, padre:, respuesta:,
                                origen:, detalle_origen:, actor:, reversa_de:, evento:, request_key:, request_fingerprint:,
                                reversion_asignacion_regularizacion_faltante: nil, asignacion_faltante_nota_credito: nil)
      existencia_anterior = normalizar_cantidad(articulo.existencia || 0)
      nueva_existencia = calcular_existencia(articulo, movimiento, operador)
      if operador == '-' && nueva_existencia < 0 &&
          capturar_faltante_permitido?(origen, detalle_origen, articulo, evento, fecha_movimiento)
        saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: articulo.id)
        unless saldo && saldo.cantidad_base.to_d == existencia_anterior && existencia_anterior >= 0
          raise Error, 'La existencia física y el saldo WAC deben coincidir antes de capturar un faltante.'
        end
        nueva_existencia = BigDecimal('0')
      end
      cantidad_aplicada = (nueva_existencia - existencia_anterior).abs
      if operador == '-' && nueva_existencia < 0
        raise Error, "#{ConfiguracionCosteo.mensaje_bloqueo_salida_negativa} Artículo: #{articulo.nombre.titleize}."
      end
      if operador == '-' && nueva_existencia < Contabilidad::ReconocimientoVentaElectronica.reservado(articulo.id)
        raise Error, 'La salida consumiría existencia reservada para ventas electrónicas pendientes de aceptación.'
      end

      registro = construir_movimiento(
        movimiento.merge('cantidad_en_unidades' => cantidad_aplicada), operador, fecha_movimiento, accion, padre, cantidad_aplicada,
        origen: origen, detalle_origen: detalle_origen, reversa_de: reversa_de,
        actor: actor,
        reversion_asignacion_regularizacion_faltante: reversion_asignacion_regularizacion_faltante,
        asignacion_faltante_nota_credito: asignacion_faltante_nota_credito,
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
                                  origen:, detalle_origen:, actor:, reversa_de:, reversion_asignacion_regularizacion_faltante:,
                                  asignacion_faltante_nota_credito:,
                                  evento:, request_key:, request_fingerprint:)
      MovimientosInventario.new(
        user_id: actor&.id || get_current_user['id'],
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
        reversion_asignacion_regularizacion_faltante: reversion_asignacion_regularizacion_faltante,
        asignacion_faltante_nota_credito: asignacion_faltante_nota_credito,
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
