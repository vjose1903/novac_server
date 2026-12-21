class Produccion < ApplicationRecord
  belongs_to :user

  attribute :user

  has_many :detalles_produccion, dependent: :destroy
  has_one :reversion, class_name: 'ReversionProduccion', dependent: :restrict_with_error

  attr_accessor :destruyendo_con_reversion
  before_destroy :bloquear_destruccion_sin_reversion, unless: :destruyendo_con_reversion, prepend: true
  before_update :bloquear_actualizacion_revertida

  # =========================================================================================================

  def self.create_update_produccion(params, is_save=false)
    res = Response.new
    es_nueva = params['id'].blank?
    accion_idempotente = es_nueva ? 'create' : 'update'
    begin
      idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :produccion)
      payload_fingerprint = Inventario::Idempotency.payload_from(params, wrapper: :produccion).merge('actor_id' => get_current_user[:id])
      payload_fingerprint['record_id'] = params['id'].to_i unless es_nueva
      fingerprint = Inventario::Idempotency.fingerprint(payload_fingerprint)
    rescue Inventario::Idempotency::Error => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    tipo_factura_id = TipoFacturaManagement.get_by_key(TiposFacturasKey.produccion)&.id
    unless tipo_factura_id
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg('No se encontró el tipo de factura para generar el número de producción.')
      return res
    end

    begin
      Produccion.transaction do
        Inventario::Ledger.lock!
        if (request = Inventario::Idempotency.find_request!(
          entity_type: 'produccion', action: accion_idempotente, key: idempotency_key, fingerprint: fingerprint
        ))
          res.set_data(request.response_payload)
          res.add_msg('Producción ya procesada; se devolvió el resultado original.')
          next
        end

        if es_nueva && (existente = Produccion.lock.find_by(idempotency_key: idempotency_key))
          Inventario::Idempotency.resolve!(existente, fingerprint)
          res.set_data(serialize_parser(existente, { all: true }))
          res.add_msg('Producción ya registrada; se devolvió el registro existente.')
          next
        end

        if es_nueva && SecuenciaFactura.bloquear(tipo_factura_id).nil?
          raise ProductionStockError, 'No existe la secuencia de producción; contacte a soporte.'
        end

        produccion = params['id'].present? ? Produccion.lock.find(params['id']) : Produccion.new
        editando = produccion.persisted?
        detalles_anteriores = editando ? produccion.detalles_produccion.includes(ingredientes_produccion: :articulo).lock.to_a : []
        detalles_payload = params[:detalles_produccion] || params['detalles_produccion']
        raise ProductionStockError, 'Debe especificar los productos de la producción.' unless detalles_payload.is_a?(Array) && detalles_payload.any?

        validar_ids_detalle!(detalles_payload, detalles_anteriores)
        ids_articulos = detalles_anteriores.flat_map do |detalle|
          [detalle.articulo_id, *detalle.ingredientes_produccion.map(&:articulo_id)]
        end
        ids_articulos.concat(articulos_de_payload(detalles_payload))
        bloquear_articulos_en_orden!(ids_articulos)

        verificar_reproceso_valorizado!(produccion, detalles_anteriores) if editando

        if editando && detalles_anteriores.any? { |detalle| !detalle.has_inventory_snapshot? }
          raise ProductionStockError, 'Esta producción es histórica y no tiene desglose de ingredientes para revertirla de forma segura.'
        end

        detalles_anteriores.each(&:reverse_inventory_movements!)
        detalles_anteriores.each(&:destroy!)

        produccion.user_id = get_current_user[:id]
        produccion.numero ||= SecuenciaFactura.find_secuencia(tipo_factura_id)
        produccion.fecha_equivalente = CajaOperativa.fecha_documento(params['fecha_equivalente'] || params[:fecha_equivalente]) if es_nueva
        if es_nueva
          produccion.idempotency_key = idempotency_key
          produccion.request_fingerprint = fingerprint
        end
        produccion.save!

        movimientos_por_detalle = {}
        detalles_payload.each do |payload|
          detalle = DetalleProduccion.build_with_ingredients!(payload, produccion)
          if Inventario::CapacidadesProduccion.habilitada? && (detalle.costo_conversion_funcional.nil? || detalle.tratamiento_desperdicio.blank?)
            raise ProductionStockError, 'Indique el costo de conversión y el tratamiento del desperdicio para cada producto.'
          end
          movimientos_por_detalle["DetalleProduccion:#{detalle.id}"] = detalle.apply_inventory_movements!
        end
        Contabilidad::AsientosAutomaticos::TransferenciaProduccion.new.procesar!(
          produccion: produccion,
          movimientos_por_detalle: movimientos_por_detalle,
          actor: produccion.user
        )

        unless editando
          result = updateSecuencias(tipo_factura_id)
          raise ProductionStockError, result.get_msgs.to_a.join(' ') unless result.status_valid
        end

        produccion.reload
        response_payload = serialize_parser(produccion, { all: true })
        Inventario::Idempotency.store_request!(
          entity_type: 'produccion',
          action: accion_idempotente,
          key: idempotency_key,
          fingerprint: fingerprint,
          record_id: produccion.id,
          actor_id: get_current_user[:id],
          response_payload: response_payload
        )
        res.set_data(response_payload)
        res.add_msg(editando ? 'Producción actualizada correctamente.' : 'Producción creada correctamente.')
      end
    rescue ProductionStockError => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue Inventario::TransferenciaProduccionValorizada::Error, Contabilidad::AsientosAutomaticos::ReglaIncompletaError => error
      res.add_msgs(error.respond_to?(:errores) ? error.errores : [error.message])
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordInvalid => error
      res.add_msgs(error.record.errors.full_messages)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordNotFound
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'produccion', action: accion_idempotente, idempotency_key: idempotency_key)
      if request && request.request_fingerprint == fingerprint
        res.set_data(request.response_payload)
        res.add_msg('Producción ya procesada; se devolvió el resultado original.')
      else
        res.add_msg('No se encontró la producción indicada.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    rescue ActiveRecord::RecordNotUnique
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'produccion', action: es_nueva ? 'create' : 'update', idempotency_key: idempotency_key)
      existente = Produccion.find_by(idempotency_key: idempotency_key) if es_nueva
      if request && request.request_fingerprint == fingerprint
        res.set_data(request.response_payload)
        res.add_msg('Producción ya procesada; se devolvió el resultado original.')
      elsif existente && existente.request_fingerprint == fingerprint
        res.set_data(serialize_parser(existente, { all: true }))
        res.add_msg('Producción ya registrada; se devolvió el registro existente.')
      else
        res.add_msg('La clave de idempotencia ya se utilizó con datos distintos.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end

    res
  end

  def self.destruir_con_reversion(id, params)
    res = Response.new
    begin
      idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :produccion)
      fingerprint = Inventario::Idempotency.fingerprint(
        Inventario::Idempotency.payload_from(params, wrapper: :produccion).merge(
          'actor_id' => get_current_user[:id], 'record_id' => id.to_i
        )
      )

      Produccion.transaction do
        Inventario::Ledger.lock!
        if (request = Inventario::Idempotency.find_request!(
          entity_type: 'produccion', action: 'delete', key: idempotency_key, fingerprint: fingerprint
        ))
          res.set_data(request.response_payload)
          res.add_msg('Producción ya eliminada; se devolvió el resultado original.')
          next
        end

        produccion = Produccion.lock.find(id)
        raise ProductionStockError, 'No se puede eliminar una producción revertida; debe conservarse el registro original y su auditoría.' if produccion.reversion
        detalles = produccion.detalles_produccion.includes(ingredientes_produccion: :articulo).lock.to_a
        bloquear_articulos_en_orden!(detalles.flat_map { |detalle| [detalle.articulo_id, *detalle.ingredientes_produccion.map(&:articulo_id)] })
        verificar_reproceso_valorizado!(produccion, detalles)
        if detalles.any? { |detalle| !detalle.has_inventory_snapshot? }
          raise ProductionStockError, 'No se puede borrar esta producción porque no conserva el desglose de ingredientes necesario para revertir el inventario.'
        end

        detalles.each(&:reverse_inventory_movements!)
        produccion.destruyendo_con_reversion = true
        produccion.destroy!
        response_payload = { deleted: true, id: id.to_i }
        Inventario::Idempotency.store_request!(
          entity_type: 'produccion', action: 'delete', key: idempotency_key,
          fingerprint: fingerprint, record_id: id.to_i, actor_id: get_current_user[:id],
          response_payload: response_payload
        )
        res.set_data(response_payload)
        res.add_msg('Producción eliminada y movimientos de inventario revertidos.')
      end
    rescue ProductionStockError => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue Inventario::TransferenciaProduccionValorizada::Error, Contabilidad::AsientosAutomaticos::ReglaIncompletaError => error
      res.add_msgs(error.respond_to?(:errores) ? error.errores : [error.message])
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordInvalid => error
      res.add_msgs(error.record.errors.full_messages)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordNotFound
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'produccion', action: 'delete', idempotency_key: idempotency_key)
      if request && request.request_fingerprint == fingerprint
        res.set_data(request.response_payload)
        res.add_msg('Producción ya eliminada; se devolvió el resultado original.')
      else
        res.add_msg('No se encontró la producción indicada.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    rescue ActiveRecord::RecordNotUnique
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'produccion', action: 'delete', idempotency_key: idempotency_key)
      if request && request.request_fingerprint == fingerprint
        res.set_data(request.response_payload)
        res.add_msg('Producción ya eliminada; se devolvió el resultado original.')
      else
        res.add_msg('La clave de idempotencia ya se utilizó con datos distintos.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end
    res
  end

  def self.revertir!(produccion_id, atributos, actor:)
    res = Response.new
    fecha_raw = read_reversal_param(atributos, :fecha_efectiva).to_s
    motivo = read_reversal_param(atributos, :motivo).to_s.strip
    request_key = read_reversal_param(atributos, :request_key).to_s.strip
    raise ArgumentError, 'La fecha de reversa es obligatoria y debe usar formato ISO.' if fecha_raw.blank?
    fecha = Date.iso8601(fecha_raw)
    raise ArgumentError, 'El motivo de reversa es obligatorio.' if motivo.blank?
    raise ArgumentError, 'El motivo no puede superar 1000 caracteres.' if motivo.length > 1000
    raise ArgumentError, 'La clave de idempotencia de la reversa es obligatoria.' if request_key.blank? || request_key.length > 128
    raise ArgumentError, 'El usuario autenticado no está disponible.' unless actor&.persisted?

    fingerprint = Inventario::Ledger.fingerprint(
      produccion_id: produccion_id.to_i, fecha_efectiva: fecha, motivo: motivo,
      request_key: request_key, actor_id: actor.id
    )
    transaction do
      Inventario::Ledger.lock!
      produccion = includes(detalles_produccion: :ingredientes_produccion).lock.find(produccion_id)
      produccion.lock!
      existente = ReversionProduccion.lock.find_by(request_key: request_key)
      if existente
        unless existente.request_fingerprint == fingerprint && existente.produccion_id == produccion.id
          raise Inventario::Idempotency::Conflict, 'La clave de reversa ya fue utilizada con otro registro o contenido.'
        end
        res.set_data(serialize_parser(produccion.reload, { all: true }))
        res.add_msg('Producción ya revertida; se devolvió el resultado original.')
        next
      end
      raise Inventario::Idempotency::Conflict, 'La producción ya tiene una reversa con otra clave.' if produccion.reversion

      detalles = produccion.detalles_produccion.includes(ingredientes_produccion: :articulo).order(:id).lock.to_a
      raise ProductionStockError, 'La producción no conserva detalles para demostrar su reversión.' if detalles.empty?
      raise ProductionStockError, 'La producción no tiene una fecha efectiva confiable.' if produccion.fecha_equivalente.blank?
      raise ProductionStockError, 'Esta producción no tiene snapshots de ingredientes verificables; no se puede revertir automáticamente.' if detalles.any? { |detalle| !detalle.has_inventory_snapshot? }
      ids_articulos = detalles.flat_map { |detalle| [detalle.articulo_id, *detalle.ingredientes_produccion.map(&:articulo_id)] }.compact.uniq.sort
      articulos = Articulo.where(id: ids_articulos).order(:id).lock.to_a
      raise ProductionStockError, 'Uno o más artículos de la producción no existen.' unless articulos.map(&:id) == ids_articulos

      fisicos, wac = validar_fuentes_reversion!(produccion, detalles)
      fecha_minima = ([produccion.fecha_equivalente&.to_date] + fisicos.map { |fila| fila.fecha_efectiva&.to_date } + wac.map { |fila| fila.fecha_efectiva&.to_date }).compact.max
      raise ProductionStockError, 'La fecha de reversa no puede ser anterior a la producción ni a sus movimientos originales.' if fecha_minima && fecha < fecha_minima
      eventos_asiento = ContabilizacionAutomatica.where(
        evento_key: Contabilidad::AsientosAutomaticos::TransferenciaProduccion::EVENTO_KEY,
        origen_type: name, origen_id: produccion.id, revision: 1
      ).order(:id).lock.to_a
      raise ProductionStockError, 'Hay más de una contabilización automática de transferencia asociada a la producción; se requiere revisión antes de revertir.' if eventos_asiento.length > 1
      asiento_original = eventos_asiento.first
      PeriodoFiscal.with_open_period_for!(fecha) if system_has_contabilidad == true || asiento_original.present? || wac.any?

      reversion = ReversionProduccion.create!(
        produccion: produccion, user: actor, fecha_efectiva: fecha, motivo: motivo,
        request_key: request_key, request_fingerprint: fingerprint
      )
      Inventario::LedgerValorizado.revertir_transferencias_produccion_lote!(
        movimientos: wac, fecha_efectiva: fecha, actor: actor, request_key_prefix: "produccion:reversion:#{reversion.id}:wac"
      )
      fisicos.sort_by(&:id).reverse_each do |movimiento|
        operador = OperadoresMovimiento.return_operador(movimiento.accion) == '+' ? '-' : '+'
        resultado = MovimientosInventario.movimientos_de_inventario(
          {
            'articulo_id' => movimiento.articulo_id,
            'cantidad' => movimiento.cantidad_en_unidades,
            'cantidad_en_unidades' => movimiento.cantidad_en_unidades,
            'medida' => movimiento.medida || 'Unidad',
            'motivo' => "Reversa de producción ##{produccion.numero}: #{motivo}"
          }, operador, fecha, 'movimiento', {},
          origen: produccion, detalle_origen: movimiento.origen_detalle, reversa_de: movimiento,
          evento: 'produccion_reversion',
          request_key: "produccion:reversion:#{reversion.id}:fisico:#{movimiento.id}",
          request_fingerprint: Inventario::Ledger.fingerprint(
            reversion_id: reversion.id, movimiento_id: movimiento.id, fecha: fecha, motivo: motivo,
            articulo_id: movimiento.articulo_id, cantidad: movimiento.cantidad_en_unidades, operador: operador
          )
        )
        raise ProductionStockError, resultado.get_msgs.to_a.join(' ') unless resultado.status_valid
      end
      Contabilidad::AsientosAutomaticos::TransferenciaProduccion.new.revertir!(reversion: reversion, actor: actor) if asiento_original.present?

      payload = serialize_parser(produccion.reload, { all: true })
      res.set_data(payload)
      res.add_msg('Producción revertida correctamente; el registro original se conservó para auditoría.')
    end
    res
  rescue ArgumentError, Date::Error, Inventario::Idempotency::Error, Inventario::Idempotency::Conflict,
    ProductionStockError, Inventario::LedgerValorizado::Error, Inventario::MovimientoFisico::Error,
    PeriodoFiscal::PeriodoCerradoError, Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
    ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
    res ||= Response.new
    res.add_msg(error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res
  end

  def self.validar_fuentes_reversion!(produccion, detalles)
    fisicos = []
    wac = []
    detalles.each do |detalle|
      detalle.ingredientes_produccion.each do |ingrediente|
        fisicos << fuente_fisica_reversion!(produccion, ingrediente, operador: '-')
        wac << fuente_wac_reversion!(produccion, ingrediente, direccion: 'salida')
      end
      fisicos << fuente_fisica_reversion!(produccion, detalle, operador: '+')
      wac << fuente_wac_reversion!(produccion, detalle, direccion: 'entrada')
    end
    validar_sufijo_fisico_reversion!(fisicos)
    [fisicos, wac]
  end
  private_class_method :validar_fuentes_reversion!

  def self.fuente_fisica_reversion!(produccion, detalle, operador:)
    evento = operador == '+' ? 'produccion_entrada' : 'produccion_consumo'
    cantidad = detalle.cantidad_en_unidades
    filas = MovimientosInventario.where(
      origen_type: name, origen_id: produccion.id, origen_detalle_type: detalle.class.name,
      origen_detalle_id: detalle.id, articulo_id: detalle.articulo_id, evento: evento,
      cantidad_en_unidades: cantidad, fecha_efectiva: produccion.fecha_equivalente.all_day
    ).order(:id).lock.to_a
    filas = filas.select { |fila| OperadoresMovimiento.return_operador(fila.accion) == operador }
    raise ProductionStockError, 'Falta el movimiento físico exacto de un detalle de producción o hay varias coincidencias.' unless filas.length == 1 && filas.first.reversa.blank?
    filas.first
  end
  private_class_method :fuente_fisica_reversion!

  def self.fuente_wac_reversion!(produccion, detalle, direccion:)
    filas = MovimientoInventarioValorizado.where(
      origen_type: name, origen_id: produccion.id, origen_detalle_type: detalle.class.name,
      origen_detalle_id: detalle.id, articulo_id: detalle.articulo_id,
      tipo: 'transferencia_produccion', direccion: direccion, cantidad_base: detalle.cantidad_en_unidades
    ).order(:id).lock.to_a
    filas.select! { |fila| fila.fecha_efectiva.to_date == produccion.fecha_equivalente.to_date }
    raise ProductionStockError, 'Falta el movimiento WAC exacto de un detalle de producción o hay varias coincidencias.' unless filas.length == 1 && filas.first.reverso.blank?
    filas.first
  end
  private_class_method :fuente_wac_reversion!

  def self.validar_sufijo_fisico_reversion!(objetivos)
    objetivos.group_by(&:articulo_id).each do |articulo_id, grupo|
      ids_objetivo = grupo.map(&:id)
      sufijo = MovimientosInventario.where(articulo_id: articulo_id).where('id >= ?', ids_objetivo.min).order(:id).lock.to_a
      filas = sufijo.index_by(&:id)
      raise ProductionStockError, 'Un movimiento físico objetivo no está en el historial del artículo.' unless (ids_objetivo - filas.keys).empty?
      sufijo.each do |fila|
        if ids_objetivo.include?(fila.id)
          raise ProductionStockError, 'Un movimiento físico de producción ya fue reversado.' if fila.reversa.present?
          next
        end
        if fila.reversa_de_id
          original = fila.reversa_de || MovimientosInventario.find_by(id: fila.reversa_de_id)
          exacta = original && original.reversa&.id == fila.id && original.articulo_id == fila.articulo_id &&
            original.cantidad_en_unidades.to_d == fila.cantidad_en_unidades.to_d &&
            original.origen_type == fila.origen_type && original.origen_id == fila.origen_id &&
            original.origen_detalle_type == fila.origen_detalle_type && original.origen_detalle_id == fila.origen_detalle_id &&
            OperadoresMovimiento.return_operador(original.accion) != OperadoresMovimiento.return_operador(fila.accion)
          raise ProductionStockError, 'Hay una reversa física posterior no emparejada dentro del historial.' unless exacta
          next
        end
        reversa = fila.reversa
        exacta = reversa && filas[reversa.id] && reversa.reversa_de_id == fila.id &&
          reversa.cantidad_en_unidades.to_d == fila.cantidad_en_unidades.to_d &&
          fila.origen_type == reversa.origen_type && fila.origen_id == reversa.origen_id &&
          fila.origen_detalle_type == reversa.origen_detalle_type && fila.origen_detalle_id == reversa.origen_detalle_id &&
          OperadoresMovimiento.return_operador(reversa.accion) != OperadoresMovimiento.return_operador(fila.accion)
        raise ProductionStockError, 'Hay movimientos físicos posteriores o intercalados no compensados; la producción no puede revertirse.' unless exacta
      end
    end
  end
  private_class_method :validar_sufijo_fisico_reversion!

  def self.read_reversal_param(params, key)
    params.respond_to?(:key?) && (params.key?(key) || params.key?(key.to_s)) ? (params[key] || params[key.to_s]) : nil
  end
  private_class_method :read_reversal_param

  def self.validar_ids_detalle!(payloads, detalles_existentes)
    ids = payloads.map { |item| item[:id] || item['id'] }.compact.map(&:to_i)
    raise ProductionStockError, 'No se puede repetir un detalle de producción.' if ids.uniq.length != ids.length
    ids_esperados = detalles_existentes.map(&:id)
    raise ProductionStockError, 'El detalle de producción no pertenece a este registro.' unless (ids - ids_esperados).empty?
  end
  private_class_method :validar_ids_detalle!

  def self.articulos_de_payload(payloads)
    payloads.flat_map do |payload|
      payload = (payload.respond_to?(:to_unsafe_h) ? payload.to_unsafe_h : payload).with_indifferent_access
      ingredientes = payload[:ingredientes].is_a?(Array) ? payload[:ingredientes] : []
      [payload[:articulo_id], *ingredientes.map do |item|
        item = (item.respond_to?(:to_unsafe_h) ? item.to_unsafe_h : item).with_indifferent_access
        nested = item[:articulo_combo]
        item[:articulo_combo_id] || (nested.respond_to?(:key?) ? nested[:id] || nested['id'] : nil)
      end]
    end.compact.map(&:to_i)
  end
  private_class_method :articulos_de_payload

  def self.bloquear_articulos_en_orden!(ids)
    ids = ids.compact.map(&:to_i).uniq.sort
    articulos = Articulo.where(id: ids).order(:id).lock.to_a
    raise ProductionStockError, 'Uno o más artículos de la producción no existen.' unless articulos.map(&:id) == ids
  end
  private_class_method :bloquear_articulos_en_orden!

  def self.verificar_reproceso_valorizado!(produccion, detalles)
    articulos_ids = detalles.flat_map { |detalle| [detalle.articulo_id, *detalle.ingredientes_produccion.map(&:articulo_id)] }.compact.uniq
    movimientos = MovimientoInventarioValorizado.where(articulo_id: articulos_ids)
    origen_valorizado = movimientos.where(origen_type: name, origen_id: produccion.id).exists?
    asiento_registrado = ContabilizacionAutomatica.exists?(
      evento_key: 'transferencia_inventario_produccion', origen_type: name, origen_id: produccion.id
    )
    if origen_valorizado || asiento_registrado
      raise ProductionStockError, 'No se puede editar ni eliminar una producción valorizada hasta que exista su flujo de reversa contable y WAC.'
    end
    if movimientos.exists?
      raise ProductionStockError, 'No se puede editar ni eliminar esta producción histórica: sus artículos ya tienen ledger WAC, pero el costo/origen de la producción no es verificable.'
    end
  end
  private_class_method :verificar_reproceso_valorizado!

  def bloquear_destruccion_sin_reversion
    if reversion.present?
      errors.add(:base, 'No se puede eliminar una producción revertida; debe conservarse la auditoría original.')
      throw :abort
    end
    errors.add(:base, 'La producción debe eliminarse mediante el flujo de reversión de inventario.')
    throw :abort
  end
  private :bloquear_destruccion_sin_reversion

  def bloquear_actualizacion_revertida
    return unless reversion.present?
    errors.add(:base, 'No se puede modificar una producción revertida; debe conservarse su historial.')
    throw :abort
  end
  private :bloquear_actualizacion_revertida

  # =========================================================================================================================================================

  def self.filtrarProduccion(arg, params)
    res = Response.new(params)

    producciones = Produccion.all.includes(:user, :reversion, detalles_produccion: :ingredientes_produccion).order("id ASC")

    if producciones.exists?
      res.set_data(producciones, {all: true})
    else
      res.set_data([])
			cantidad_registros = Produccion.all.count
      res.add_msg(cantidad_registros == 0 ? "No existen producciones registradas." : "No existen producciones con las especificaciones introducidas")
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

end
