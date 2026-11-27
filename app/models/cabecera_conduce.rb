class CabeceraConduce < ApplicationRecord
  belongs_to :user
  belongs_to :cliente
  has_many :detalle_conduces, dependent: :destroy


  # =========================================================================================================================================================

  def self.models_includes
    includes = [
      {user: :documentos_de_identidad},
      {cliente: :documentos_de_identidad},
      {detalle_conduces: [:cabecera_conduce, :articulo]},
    ]
    return includes
  end

  def self.models_includes_for(params={})
    return nil unless params[:all] || params[:cliente] || params[:detalle_conduces]

    models_includes
  end


  # ========================================================================================================================

  def self.create_update_conduce(params, is_save=false)
    res = Response.new
    tipo_factura_id = TipoFacturaManagement.get_by_key(TiposFacturasKey.conduce)&.id
    unless tipo_factura_id
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg('No se encontró el tipo de factura para generar el número del conduce.')
      return res
    end

    operation = read_param(params, :id).present? ? 'update' : 'create'
    begin
      idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :cabecera_conduce)
      fingerprint = Inventario::Idempotency.fingerprint(
        Inventario::Idempotency.payload_from(params, wrapper: :cabecera_conduce).merge(
          'actor_id' => get_current_user[:id],
          'record_id' => read_param(params, :id).presence&.to_i
        )
      )

      CabeceraConduce.transaction do
        Inventario::Ledger.lock!
        if (request = Inventario::Idempotency.find_request!(
          entity_type: 'cabecera_conduce', action: operation, key: idempotency_key, fingerprint: fingerprint
        ))
          res = Response.new(nil, HTTP_STATUS_CODE[:ok], request.response_payload)
          res.add_msg('Conduce ya procesado; se devolvió la respuesta original.')
          next
        end

        conduce = read_param(params, :id).present? ? CabeceraConduce.lock.find_by(id: read_param(params, :id)) : CabeceraConduce.new
        unless conduce
          res.add_msg('No se encontró el conduce que intenta actualizar.')
          res.set_status(HTTP_STATUS_CODE[:not_found])
          raise ActiveRecord::Rollback
        end

        if conduce.persisted? && !conduce.estado?
          res.add_msg('No se puede editar un conduce anulado. Registre un nuevo conduce si necesita corregir el despacho.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        if conduce.persisted? && conduce.detalle_conduces.includes(detalle_factura: :cabecera_factura).any? { |detalle|
          detalle.detalle_factura&.cabecera_factura&.is_adelantada?
        }
          res.add_msg('Un conduce vinculado a facturas adelantadas no se puede editar porque cambiaría el despacho registrado. Anúlelo y registre uno nuevo.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        detalles_payload = read_param(params, :detalle_conduces)
        if !detalles_payload.is_a?(Array) || detalles_payload.empty?
          res.add_msg('Debe enviar por lo menos un artículo para registrar el conduce.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        if conduce.persisted?
          ids_actuales = conduce.detalle_conduces.lock.order(:id).pluck(:id)
          ids_enviados = detalle_ids_enviados(detalles_payload)
          if ids_detalle_duplicados(detalles_payload).any?
            res.add_msg('El detalle de un conduce no puede enviarse más de una vez en la misma edición.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end
          if detalle_ids_ajenos(ids_actuales, detalles_payload).any?
            res.add_msg('No se pueden mover detalles desde otro conduce. Verifique los artículos del documento.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end
          if (ids_actuales - ids_enviados).any?
            res.add_msg('No se pueden quitar detalles de un conduce al editarlo porque cambiaría el historial de inventario. Anúlelo y registre uno nuevo.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end
        end

        conduce.numero_conduce    = SecuenciaFactura.find_secuencia(tipo_factura_id)
        conduce.fecha_equivalente = read_param(params, :fecha_equivalente).presence || DateTime.now
        conduce.cliente_id        = read_param(params, :cliente_id)
        conduce.user_id           = get_current_user[:id]
        conduce.estado            = true

        unless conduce.valid? && conduce.save
          res.add_msgs(conduce.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        detalles_payload.each do |detalle_params|
          res_detalle = DetalleConduce.crear_actualizar_detalle_conduce(
            detalle_params,
            conduce,
            true,
            idempotency_key: "#{operation}:#{idempotency_key}"
          )
          unless res_detalle.status_valid
            res.add_msgs(res_detalle.get_msgs.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end
        end

        secuencia_resultado = updateSecuencias(tipo_factura_id)
        unless secuencia_resultado.status_valid
          res.add_msgs(secuencia_resultado.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        conduce.reload
        conduce.association(:detalle_conduces).reset
        res = Response.new
        res.set_data(conduce, { all: true })
        res.add_msg("Conduce #{operation == 'create' ? 'creado' : 'actualizado'} correctamente.")
        response_payload = res.get_data
        Inventario::Idempotency.store_request!(
          entity_type: 'cabecera_conduce',
          action: operation,
          key: idempotency_key,
          fingerprint: fingerprint,
          record_id: conduce.id,
          actor_id: get_current_user[:id],
          response_payload: response_payload
        )
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordNotUnique
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'cabecera_conduce', action: operation, idempotency_key: idempotency_key)
      if request && request.request_fingerprint == fingerprint
        res = Response.new(nil, HTTP_STATUS_CODE[:ok], request.response_payload)
        res.add_msg('Conduce ya procesado; se devolvió la respuesta original.')
      else
        res.add_msg('La clave de idempotencia ya se utilizó con datos distintos.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end
    res
  end

	# =========================================================================================================================================================
	def self.filtrarConduces(arg, params)
		res = Response.new(params)

		conduces = CabeceraConduce
		.joins("inner join clientes on clientes.id = cabecera_conduces.cliente_id")
		.where("lower(cabecera_conduces.numero_conduce || ' ' || clientes.nombre || ' ' || clientes.apellido) LIKE lower(?) AND cabecera_conduces.estado = ?", "%#{CabeceraConduce.sanitize_sql_like(arg.to_s.strip)}%", true)
		.order("cabecera_conduces.id DESC")

		if conduces.exists?
			res.set_data(conduces, {all: true}, CabeceraConduce.models_includes)
		else
			cantidad_registros = CabeceraConduce.where({estado: true}).count
			res.add_msg(cantidad_registros == 0 ? "No existen conduces de mercancías registrados." : "No existen conduces con las especificaciones introducidas.")
			res.set_empty_collection_status(cantidad_registros)
		end

		return res
	end

	# ===================================================================================================================================================

	def self.revertir(conduce_a_anular)
		res                 = Response.new
		CabeceraConduce.transaction do
      Inventario::Ledger.lock!
			conduce_a_anular.lock!
			unless conduce_a_anular.estado?
				res.set_status(HTTP_STATUS_CODE[:conflict])
				res.add_msg('El conduce ya fue anulado.')
				return res
			end

			res_valid         = conduce_a_anular.procesoRevertirConduce

			if res_valid.status_valid
				conduce_a_anular.estado = false

				if conduce_a_anular.save!
					msg           =  "Conduce de mercancía anulado correctamente."
					res.add_msg(msg)
				else
					res.add_msgs(conduce_a_anular.errors.to_a)
					res.set_status(HTTP_STATUS.conflict)
				end
			else
				res.add_msgs(res_valid.get_msgs.to_a)
				res.set_status(HTTP_STATUS_CODE[:conflict])
			end

			transaction_rollback unless res.status_valid
		end

		return res
	end

	# ===================================================================================================================================================

	def procesoRevertirConduce
		res_valid     = Response.new

		self.detalle_conduces.each  do | detalle_conduce |
			res_temp    = detalle_conduce.procesoAnularConduceDetalle(self)
			return res_temp unless res_temp.status_valid
		end

		return res_valid
	end

  private_class_method def self.detalle_ids_enviados(detalles_payload)
    detalles_payload.filter_map do |detalle|
      id = detalle["id"] || detalle[:id]
      id.to_i if id.present?
    end
  end

  private_class_method def self.detalle_ids_ajenos(ids_actuales, detalles_payload)
    detalle_ids_enviados(detalles_payload) - ids_actuales
  end

  private_class_method def self.ids_detalle_duplicados(detalles_payload)
    detalle_ids_enviados(detalles_payload).tally.filter_map { |id, cantidad| id if cantidad > 1 }
  end

  private_class_method def self.read_param(params, key)
    return nil unless params.respond_to?(:key?)
    return params[key] if params.key?(key)

    params[key.to_s]
  end
end
