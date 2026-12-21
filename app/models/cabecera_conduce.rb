class CabeceraConduce < ApplicationRecord
  belongs_to :user
  belongs_to :cliente
  has_many :detalle_conduces, dependent: :destroy
  has_one :reversion, class_name: 'ReversionCabeceraConduce', dependent: :restrict_with_error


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

        if SecuenciaFactura.bloquear(tipo_factura_id).nil?
          res.add_msg('No existe la secuencia del conduce; contacte a soporte.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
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

        nuevo_conduce = !conduce.persisted?
        conduce.numero_conduce    ||= SecuenciaFactura.find_secuencia(tipo_factura_id)
        conduce.fecha_equivalente = if nuevo_conduce
                                      CajaOperativa.fecha_documento(read_param(params, :fecha_equivalente))
                                    else
                                      conduce.fecha_equivalente
                                    end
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

        secuencia_resultado = nuevo_conduce ? updateSecuencias(tipo_factura_id) : Response.new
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

	def self.revertir(conduce_a_anular, atributos, actor:)
		res = Response.new
		fecha = Date.iso8601(read_param(atributos, :fecha_efectiva).to_s)
		motivo = read_param(atributos, :motivo).to_s.strip
		request_key = read_param(atributos, :request_key).to_s.strip
		raise ArgumentError, 'La fecha de reversa es obligatoria y debe usar formato ISO.' if fecha.blank?
		raise ArgumentError, 'El motivo de reversa es obligatorio.' if motivo.blank?
		raise ArgumentError, 'El motivo no puede superar 1000 caracteres.' if motivo.length > 1000
		raise ArgumentError, 'La clave de idempotencia de la reversa es obligatoria.' if request_key.blank?
		raise ArgumentError, 'El usuario autenticado no está disponible.' unless actor&.persisted?

		fingerprint = Inventario::Ledger.fingerprint(
			conduce_id: conduce_a_anular.id, fecha_efectiva: fecha, motivo: motivo,
			request_key: request_key, actor_id: actor.id
		)
		CabeceraConduce.transaction do
			Inventario::Ledger.lock!
			conduce_a_anular.lock!
			if (existente = ReversionCabeceraConduce.lock.find_by(request_key: request_key))
				unless existente.request_fingerprint == fingerprint && existente.cabecera_conduce_id == conduce_a_anular.id
					raise Inventario::Idempotency::Conflict, 'La clave de reversa ya fue utilizada con otro conduce o contenido.'
				end
				res.set_data(conduce_a_anular)
				res.add_msg('Conduce ya revertido; se devolvió el resultado original.')
				next
			end
			raise Inventario::Idempotency::Conflict, 'El conduce ya tiene una reversa con otra clave.' if conduce_a_anular.reversion
			raise Inventario::Idempotency::Conflict, 'El conduce ya fue anulado.' unless conduce_a_anular.estado?
			if asignaciones_con_nota_activa_o_pendiente?(conduce_a_anular)
				raise Inventario::Idempotency::Conflict, 'No se puede revertir el conduce mientras una nota de crédito activa o pendiente de respuesta fiscal tenga unidades reservadas de este despacho.'
			end
			if AsignacionConduceFactura.joins(:detalle_conduce)
				.where(detalle_conduces: { cabecera_conduce_id: conduce_a_anular.id }).exists?
				raise Inventario::Idempotency::Conflict, 'No se puede revertir el conduce mientras tenga cantidades asignadas a una factura.'
			end

			fecha_origenes = conduce_a_anular.detalle_conduces.map do |detalle|
				movimiento = detalle.send(:movimiento_conduce_activo)
				movimiento&.fecha_efectiva&.to_date
			end.compact
			raise Inventario::Idempotency::Conflict, 'La fecha de reversa no puede ser anterior a la salida física del conduce.' if fecha_origenes.any? { |origen| fecha < origen }
			PeriodoFiscal.with_open_period_for!(fecha) if system_has_contabilidad == true || conduce_a_anular.tiene_posting_valorizado_o_contable?

			reversion = ReversionCabeceraConduce.create!(
				cabecera_conduce: conduce_a_anular, fecha_efectiva: fecha, motivo: motivo,
				request_key: request_key, request_fingerprint: fingerprint, user: actor
			)
			resultado = conduce_a_anular.procesoRevertirConduce(reversion)
			unless resultado.status_valid
				res.add_msgs(resultado.get_msgs.to_a)
				res.set_status(HTTP_STATUS_CODE[:conflict])
				raise ActiveRecord::Rollback
			end

			detalles_con_posting = conduce_a_anular.detalle_conduces.to_a.select do |detalle|
				Inventario::MovimientoFisico.inventariable?(detalle.articulo) &&
					(detalle.contabilidad_habilitada_snapshot == true || ContabilizacionAutomatica.exists?(
						evento_key: %w[factura_venta_costo_ventas conduce_independiente_costo_diferido], origen_type: 'DetalleConduce', origen_id: detalle.id, revision: 1
					))
			end
			directos = detalles_con_posting.select do |detalle|
				ContabilizacionAutomatica.exists?(evento_key: 'factura_venta_costo_ventas', origen_type: 'DetalleConduce', origen_id: detalle.id, revision: 1)
			end
			diferidos = detalles_con_posting.select do |detalle|
				ContabilizacionAutomatica.exists?(evento_key: 'conduce_independiente_costo_diferido', origen_type: 'DetalleConduce', origen_id: detalle.id, revision: 1)
			end
			Contabilidad::AsientosAutomaticos::CostoConduce.new.revertir!(
				reversion: reversion, detalles: directos, actor: actor
			) if directos.any?
			Contabilidad::AsientosAutomaticos::CostoConduceDiferido.new.revertir!(
				reversion: reversion, detalles: diferidos, actor: actor
			) if diferidos.any?

			conduce_a_anular.update!(estado: false)
			res.set_data(conduce_a_anular)
			res.add_msg('Conduce de mercancía revertido correctamente.')
		end
		res
	rescue ArgumentError, Date::Error, Inventario::Idempotency::Error, Inventario::Idempotency::Conflict,
		PeriodoFiscal::PeriodoCerradoError, Inventario::LedgerValorizado::Error,
		Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
		Contabilidad::AsientosAutomaticos::ErrorPersistencia,
		ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
		res ||= Response.new
		res.add_msg(error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message)
		res.set_status(HTTP_STATUS_CODE[:conflict])
		res
	end

	def self.asignaciones_con_nota_activa_o_pendiente?(conduce)
		tipos_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
		AsignacionDespachoNotaCredito.joins(:detalle_conduce, detalle_factura_nota: { factura_aplicada: :nota })
			.where(detalle_conduces: { cabecera_conduce_id: conduce.id }, notas: { tipo_factura_id: tipos_credito })
			.where('(notas.estado = TRUE OR notas.id IN (?))', Nota.credit_note_pending_ids)
			.exists?
	end

	# ===================================================================================================================================================

	def procesoRevertirConduce(reversion)
		res_valid     = Response.new
		wac_ids = MovimientoInventarioValorizado.where(
			origen_type: 'CabeceraConduce', origen_id: id, origen_detalle_type: 'DetalleConduce',
			tipo: 'venta', direccion: 'salida'
		).pluck(:origen_detalle_id, :id).to_h
		cogs_ids = ContabilizacionAutomatica.where(
			evento_key: %w[factura_venta_costo_ventas conduce_independiente_costo_diferido], origen_type: 'DetalleConduce',
			origen_id: detalle_conduces.select(:id), revision: 1, estado: 'procesada'
		).pluck(:origen_id)
		detalles_ordenados = detalle_conduces.includes(:detalle_factura).to_a.sort_by do |detalle|
			[-(wac_ids[detalle.id] || 0), -detalle.id]
		end
		detalles_valorizables = detalles_ordenados.select do |detalle|
			detalle_requiere_valorizar?(detalle, wac_ids.keys, cogs_ids)
		end
		movimientos_wac = []
		eventos_cogs = []
		hay_posting = false
		unless detalles_valorizables.empty?
			movimientos_wac = MovimientoInventarioValorizado.where(
				origen_type: 'CabeceraConduce', origen_id: id, origen_detalle_type: 'DetalleConduce',
				origen_detalle_id: detalles_valorizables.map(&:id), tipo: 'venta', direccion: 'salida'
			).order(:id).lock.to_a
			eventos_cogs = ContabilizacionAutomatica.where(
				evento_key: %w[factura_venta_costo_ventas conduce_independiente_costo_diferido], origen_type: 'DetalleConduce',
				origen_id: detalles_valorizables.map(&:id), revision: 1
			).where(estado: 'procesada').lock.to_a
			eventos_cogs_ids = eventos_cogs.map(&:origen_id)
			detalles_sin_evidencia_snapshot = detalles_valorizables.select do |detalle|
				detalle.contabilidad_habilitada_snapshot.nil? && !eventos_cogs_ids.include?(detalle.id)
			end
			if detalles_sin_evidencia_snapshot.any?
				res_valid.add_msg('Hay detalles al_conducir históricos sin snapshot de contabilidad ni asiento COGS verificable; no se puede determinar si corresponde compensar el asiento.')
				res_valid.set_status(HTTP_STATUS_CODE[:conflict])
				return res_valid
			end
			eventos_no_esperados = detalles_valorizables.select do |detalle|
				detalle.contabilidad_habilitada_snapshot == false && eventos_cogs_ids.include?(detalle.id)
			end
			if eventos_no_esperados.any?
				res_valid.add_msg('El snapshot indica que contabilidad estaba apagada, pero existe un asiento COGS para el detalle; requiere revisión antes de revertir.')
				res_valid.set_status(HTTP_STATUS_CODE[:conflict])
				return res_valid
			end
			detalles_con_cogs_esperado = detalles_valorizables.select do |detalle|
				detalle.contabilidad_habilitada_snapshot == true || eventos_cogs_ids.include?(detalle.id)
			end
			eventos_con_clave_incorrecta = eventos_cogs.any? do |evento|
				detalle = detalles_valorizables.find { |row| row.id == evento.origen_id }
				clave_esperada = detalle&.cogs_conduce_independiente_snapshot == 'al_facturar' ?
					'conduce_independiente_costo_diferido' : 'factura_venta_costo_ventas'
				clave_esperada != evento.evento_key
			end
			hay_posting = movimientos_wac.any? || eventos_cogs.any?
			if hay_posting
				eventos_esperados = eventos_cogs.select { |evento| detalles_con_cogs_esperado.any? { |detalle| detalle.id == evento.origen_id } }
				unless movimientos_wac.length == detalles_valorizables.length && movimientos_wac.map(&:origen_detalle_id).uniq.length == detalles_valorizables.length &&
					eventos_esperados.length == detalles_con_cogs_esperado.length && eventos_esperados.map(&:origen_id).uniq.length == detalles_con_cogs_esperado.length &&
					eventos_cogs.length == eventos_esperados.length && !eventos_con_clave_incorrecta
					res_valid.add_msg('El historial del conduce tiene WAC o COGS incompletos; no se puede anular sin descuadrar inventario y contabilidad.')
					res_valid.set_status(HTTP_STATUS_CODE[:conflict])
					return res_valid
				end
			end
			if !hay_posting
				res_valid.add_msg('El conduce tiene detalles al_conducir pero no conserva una salida WAC verificable; no se puede revertir solo la existencia física.')
				res_valid.set_status(HTTP_STATUS_CODE[:conflict])
				return res_valid
			end
		end

		ids_salida_wac = movimientos_wac.map(&:origen_detalle_id)
		detalles_fisicos_sin_wac = detalles_ordenados.select do |detalle|
			next false unless Inventario::MovimientoFisico.inventariable?(detalle.articulo)

			movimiento_fisico = detalle.send(:movimiento_conduce_activo)
			movimiento_fisico && !ids_salida_wac.include?(detalle.id) &&
				OperadoresMovimiento.return_operador(movimiento_fisico.accion) == '-' && movimiento_fisico.cantidad_en_unidades.to_d.positive?
		end
		if detalles_fisicos_sin_wac.any? { |detalle| SaldoInventarioValorizado.exists?(articulo_id: detalle.articulo_id) || MovimientoInventarioValorizado.exists?(articulo_id: detalle.articulo_id) }
			res_valid.add_msg('Este conduce tiene una salida física sin WAC fuente y el artículo ya tiene historial valorizado. No se puede revertir solo la existencia física sin descuadrar el ledger; requiere revisión del historial.')
			res_valid.set_status(HTTP_STATUS_CODE[:conflict])
			return res_valid
		end

		detalles_ordenados.each do |detalle_conduce|
			res_temp = detalle_conduce.procesoAnularConduceDetalle(self, reversion: reversion)
			return res_temp unless res_temp.status_valid
		end

		if hay_posting
			Inventario::LedgerValorizado.revertir_ventas_lote!(
				movimientos: movimientos_wac,
				fecha_efectiva: reversion.fecha_efectiva,
				actor: reversion.user,
				request_key_prefix: "conduce-wac-reversa:#{reversion.id}:#{reversion.request_key}"
			)
		end

		return res_valid
	end

	def tiene_posting_valorizado_o_contable?
		wac_ids = MovimientoInventarioValorizado.where(
			origen_type: 'CabeceraConduce', origen_id: id, origen_detalle_type: 'DetalleConduce',
			tipo: 'venta', direccion: 'salida'
		).pluck(:origen_detalle_id)
		cogs_ids = ContabilizacionAutomatica.where(
			evento_key: %w[factura_venta_costo_ventas conduce_independiente_costo_diferido], origen_type: 'DetalleConduce',
			origen_id: detalle_conduces.select(:id), revision: 1, estado: 'procesada'
		).pluck(:origen_id)
		detalle_ids = detalle_conduces.to_a.select do |detalle|
			detalle_requiere_valorizar?(detalle, wac_ids, cogs_ids)
		end.map(&:id)
		return false if detalle_ids.empty?

		MovimientoInventarioValorizado.exists?(origen_type: 'CabeceraConduce', origen_id: id, origen_detalle_type: 'DetalleConduce', origen_detalle_id: detalle_ids) ||
			ContabilizacionAutomatica.exists?(evento_key: %w[factura_venta_costo_ventas conduce_independiente_costo_diferido], origen_type: 'DetalleConduce', origen_id: detalle_ids, revision: 1)
	end

	def detalle_requiere_valorizar?(detalle, ids_wac, ids_cogs)
		return false unless Inventario::MovimientoFisico.inventariable?(detalle.articulo)
		return true if detalle.evento_salida_factura_adelantada == 'al_conducir'
		return false unless detalle.detalle_factura_id.nil? && %w[al_conducir al_facturar].include?(detalle.cogs_conduce_independiente_snapshot)

		detalle.contabilidad_habilitada_snapshot == true || ids_wac.include?(detalle.id) || ids_cogs.include?(detalle.id)
	end

  private_class_method def self.detalle_ids_enviados(detalles_payload)
    detalles_payload.map do |detalle|
      id = detalle["id"] || detalle[:id]
      id.to_i if id.present?
    end.compact
  end

  private_class_method def self.detalle_ids_ajenos(ids_actuales, detalles_payload)
    detalle_ids_enviados(detalles_payload) - ids_actuales
  end

  private_class_method def self.ids_detalle_duplicados(detalles_payload)
    detalle_ids_enviados(detalles_payload).group_by(&:itself).select { |_id, ids| ids.length > 1 }.keys
  end

  private_class_method def self.read_param(params, key)
    return nil unless params.respond_to?(:key?)
    return params[key] if params.key?(key)

    params[key.to_s]
  end
end
