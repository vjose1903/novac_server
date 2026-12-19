class Produccion < ApplicationRecord
  belongs_to :user

  attribute :user

  has_many :detalles_produccion, dependent: :destroy

  # =========================================================================================================

  def self.create_update_produccion(params, is_save=false)
		res                                   = Response.new
    Produccion.transaction do
      # La secuencia se bloquea ANTES de leer el numero: dos producciones concurrentes no pueden recibir el mismo.
      if SecuenciaFactura.bloquear(16).nil?
        res.add_msg("No existe la secuencia de producciones; contacte a soporte.")
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

			produccion                          = Produccion.where(:id => params["id"]).first_or_initialize

      produccion.user_id                  = get_current_user[:id]
      produccion.numero                   = SecuenciaFactura.find_secuencia(16)
      produccion.fecha_equivalente        = if produccion.persisted?
                                            params["fecha_equivalente"].presence || produccion.fecha_equivalente
                                          else
                                            CajaOperativa.fecha_documento(params["fecha_equivalente"])
                                          end
      produccion.valid?

      dependencias = [ {modelo: DetalleProduccion, key_object: "detalles_produccion", padre: produccion} ]

      res = crear_actualizar_dependencias(dependencias, params, false) { |key_object, dependencia_data|
        produccion.detalles_produccion    = dependencia_data if key_object == "detalles_produccion"
      }

      if res.status_valid && produccion.errors.empty? && (!is_save || (is_save && produccion.save!))

        res                               = updateSecuencias(16)

        if res.status_valid
          res.set_data(produccion, {all: true})
          res.add_msg("Produccion creada correctamente.")

        else
          res.add_msgs(res.get_msgs)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

      else
        res.add_msgs(produccion.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      raise ActiveRecord::Rollback if !produccion.errors.empty? || !res.status_valid
    end

		return res
  end

  # =========================================================================================================================================================

  def self.filtrarProduccion(arg, params)
    res = Response.new(params)

    producciones = Produccion.all.includes(:detalles_produccion, :user).order("id ASC")

    if producciones.exists?
      res.set_data(producciones, {all: true})
    else
      res.set_data([])
			cantidad_registros = Produccion.all.count
      res.add_msg(cantidad_registros == 0 ? "No existen producciones registradas." : "No existen producciones con las especificaciones introducidas")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

end
