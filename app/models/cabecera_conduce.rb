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
    if params["id"].present?
      conduce_existente = CabeceraConduce.includes(detalle_conduces: { detalle_factura: :cabecera_factura }).find_by(id: params["id"])
      if conduce_existente&.detalle_conduces&.any? { |detalle| detalle.detalle_factura&.cabecera_factura&.is_adelantada? }
        res.set_status(HTTP_STATUS_CODE[:conflict])
        res.add_msg('Un conduce vinculado a facturas adelantadas no se puede editar porque cambiaría el despacho registrado. Anúlelo y registre uno nuevo.')
        return res
      end
    end

    tipo_factura_id = TipoFacturaManagement.get_by_key(TiposFacturasKey.conduce)&.id
    unless tipo_factura_id
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg('No se encontró el tipo de factura para generar el número del conduce.')
      return res
    end

    CabeceraConduce.transaction do

      conduce                      = CabeceraConduce.where(:id => params["id"]).first_or_initialize
      conduce.lock! if conduce.persisted?

      if conduce.persisted? && params["detalle_conduces"].is_a?(Array)
        ids_actuales = conduce.detalle_conduces.lock.order(:id).pluck(:id)
        ids_enviados = detalle_ids_enviados(params["detalle_conduces"])
        ids_duplicados = ids_detalle_duplicados(params["detalle_conduces"])
        if ids_duplicados.any?
          res.add_msg('El detalle de un conduce no puede enviarse más de una vez en la misma edición.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          transaction_rollback
        end

        ids_ajenos = detalle_ids_ajenos(ids_actuales, params["detalle_conduces"])
        if ids_ajenos.any?
          res.add_msg('No se pueden mover detalles desde otro conduce. Verifique los artículos del documento.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          transaction_rollback
        end

        ids_omitidos = ids_actuales - ids_enviados
        if ids_omitidos.any?
          res.add_msg('No se pueden quitar detalles de un conduce al editarlo porque cambiaría el historial de inventario. Anule el conduce completo y registre uno nuevo.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          transaction_rollback
        end
      end

      conduce.numero_conduce       = SecuenciaFactura.find_secuencia(tipo_factura_id)
      conduce.fecha_equivalente    = params["fecha_equivalente"] ? params["fecha_equivalente"] : DateTime.now
      conduce.cliente_id           = params["cliente_id"]
      conduce.user_id              = get_current_user[:id]
			conduce.estado               = true

      conduce.valid?

      dependencias = [
        {modelo: DetalleConduce, key_object: "detalle_conduces", padre: conduce},
      ]

      res = crear_actualizar_dependencias(dependencias, params) { |key_object, dependencia_data|
        conduce.detalle_conduces   = dependencia_data if key_object == 'detalle_conduces'
      }

      if res.status_valid && conduce.errors.empty? && (!is_save || (is_save && conduce.save!))

        result                     = updateSecuencias(tipo_factura_id)

        if result.status_valid
          res.set_data(conduce, {all: true})
          action = params["id"] ? 'actualizado' : 'creado'
          res.add_msg("Conduce #{action} correctamente.")

        else
          res.add_msgs(result.get_msgs.to_a)
          res.set_status(HTTP_STATUS.conflict)
        end

      else
        res.add_msgs(conduce.errors.to_a)
        res.set_status(HTTP_STATUS.conflict)
      end

      transaction_rollback if !conduce.errors.empty? || !res.status_valid
    end
    return res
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
end
