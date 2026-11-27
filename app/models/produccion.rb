class Produccion < ApplicationRecord
  belongs_to :user

  attribute :user

  has_many :detalles_produccion, dependent: :destroy

  attr_accessor :destruyendo_con_reversion
  before_destroy :bloquear_destruccion_sin_reversion, unless: :destruyendo_con_reversion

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

        if editando && detalles_anteriores.any? { |detalle| !detalle.has_inventory_snapshot? }
          raise ProductionStockError, 'Esta producción es histórica y no tiene desglose de ingredientes para revertirla de forma segura.'
        end

        detalles_anteriores.each(&:reverse_inventory_movements!)
        detalles_anteriores.each(&:destroy!)

        produccion.user_id = get_current_user[:id]
        produccion.numero ||= SecuenciaFactura.find_secuencia(tipo_factura_id)
        produccion.fecha_equivalente = params['fecha_equivalente'].presence || DateTime.now
        if es_nueva
          produccion.idempotency_key = idempotency_key
          produccion.request_fingerprint = fingerprint
        end
        produccion.save!

        detalles_payload.each do |payload|
          detalle = DetalleProduccion.build_with_ingredients!(payload, produccion)
          detalle.apply_inventory_movements!
        end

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
        detalles = produccion.detalles_produccion.includes(ingredientes_produccion: :articulo).lock.to_a
        bloquear_articulos_en_orden!(detalles.flat_map { |detalle| [detalle.articulo_id, *detalle.ingredientes_produccion.map(&:articulo_id)] })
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

  def self.validar_ids_detalle!(payloads, detalles_existentes)
    ids = payloads.map { |item| item[:id] || item['id'] }.compact.map(&:to_i)
    raise ProductionStockError, 'No se puede repetir un detalle de producción.' if ids.uniq.length != ids.length
    ids_esperados = detalles_existentes.map(&:id)
    raise ProductionStockError, 'El detalle de producción no pertenece a este registro.' unless (ids - ids_esperados).empty?
  end
  private_class_method :validar_ids_detalle!

  def self.articulos_de_payload(payloads)
    payloads.flat_map do |payload|
      payload = payload.with_indifferent_access
      ingredientes = payload[:ingredientes].is_a?(Array) ? payload[:ingredientes] : []
      [payload[:articulo_id], *ingredientes.map do |item|
        item = item.with_indifferent_access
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

  def bloquear_destruccion_sin_reversion
    errors.add(:base, 'La producción debe eliminarse mediante el flujo de reversión de inventario.')
    throw :abort
  end
  private :bloquear_destruccion_sin_reversion

  # =========================================================================================================================================================

  def self.filtrarProduccion(arg, params)
    res = Response.new(params)

    producciones = Produccion.all.includes(:user, detalles_produccion: :ingredientes_produccion).order("id ASC")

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
