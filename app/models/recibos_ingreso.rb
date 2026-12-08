class RecibosIngreso < ApplicationRecord
  belongs_to :tipo_factura
  belongs_to :user
  belongs_to :cliente

  has_many :detalle_recibos, dependent: :destroy
  has_many :metodos_de_pago, as: :metodo_de_pago_able, class_name: 'MetodoDePago', dependent: :destroy

  has_many :incidencias, :as => :origen, dependent: :destroy, class_name: "Incidencia"

  validates :total,    presence: { :message => "El recibo no esta completado." }, numericality: { greater_than: 0, :message => "El total del recibo debe de ser mayor a 0." }

  # =========================================================================================================================================================

	def self.models_includes
		includes = [
			{user: :documentos_de_identidad},
			{cliente: :documentos_de_identidad},
			:tipo_factura,
		{detalle_recibos: [:recibos_ingreso, :cabecera_factura]},
		:metodos_de_pago,
		]
		return includes
	end

  # =========================================================================================================================================================
  def self.create_update_recibo(params, is_save=false)
    res                            = Response.new
    RecibosIngreso.transaction do
      # Orden de locks único: clientes -> facturas (por id) -> secuencia. Los balances se re-leen bajo lock.
      bloquear_para_cobro(params)

			recibo                       = RecibosIngreso.where(:id => params[:id]).first_or_initialize

      today_cuadre                 = CuadreCaja.blocks_documents_today?

      # Despues de un cuadre cerrado, recibos/facturas/notas comparten
      # CalendarEvent.next_working_day_after para saltar domingos y dias no laborables.
      fecha_equivalente            = params[:fecha_equivalente] ? params[:fecha_equivalente] : today_cuadre ? CabeceraFactura.calculateNextDay : DateTime.now

      recibo.user_id               = get_current_user[:id]
      recibo.fecha_equivalente     = fecha_equivalente
      recibo.numero_recibo         = SecuenciaFactura.find_secuencia(17)
      recibo.cliente_id            = params[:cliente_id]
      begin
        pagos                       = MetodoDePago.normalizar(params[:metodos_de_pago], params[:total], params[:forma_pago])
      rescue ArgumentError => error
        res.add_msg(error.message)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
      recibo.forma_pago            = MetodoDePago.resumen(pagos)
      recibo.tipo_factura_id       = params[:tipo_factura_id]
      recibo.estado                = params[:estado]

      recibo.devuelta              = params[:devuelta]
      recibo.bruto                 = params[:bruto]
      recibo.mora                  = params[:mora]
      recibo.total                 = params[:total]
      recibo.balance_cliente       = params[:balance_cliente]

			recibo.valid?

      dependencias = [
        {modelo: DetalleRecibo,  key_object: 'detalle_recibos',  padre: recibo},
        {modelo: Incidencia,     key_object: 'incidencias',      padre: recibo},
      ]

      devoluciones = []

      res = crear_actualizar_dependencias(dependencias, params, false) { |key_object, dependencia_data|
        recibo.detalle_recibos   = dependencia_data[:detalles]      if key_object == 'detalle_recibos'
        devoluciones             = dependencia_data[:devoluciones]  if key_object == 'detalle_recibos'
        recibo.incidencias       = dependencia_data                 if key_object == 'incidencias'
      }

      if res.status_valid
        if recibo.errors.empty? && (!is_save || (is_save && recibo.save!))
          MetodoDePago.reemplazar!(recibo, pagos)

          res_valid                = updateSecuencias(17)

          if res_valid.status_valid
            data = {"recibo": RecibosIngresoSerializer.to_hash(recibo, { all: true }) }
            data = { **data, "devoluciones": devoluciones } unless devoluciones.blank?

            res.set_data(data)
            action = params[:id] ? 'actualizado' : 'creado'
            res.add_msg("Recibo #{action} correctamente.")

          else
            res.add_msgs(res_valid.get_msgs)
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end

        else
          res.add_msgs(recibo.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
      end

      raise ActiveRecord::Rollback if !recibo.errors.empty? || !res.status_valid
    end

    return res
  end

  # Bloquea (SELECT ... FOR UPDATE) los clientes y las facturas involucradas, siempre en el mismo orden
  # (cliente primero, como delete_documentos; luego facturas ordenadas por id, luego la secuencia del recibo)
  # para evitar doble aplicación y deadlocks entre cobros concurrentes.
  def self.bloquear_para_cobro(params)
    detalles     = Array(params[:detalle_recibos]).select { |detalle| detalle.respond_to?(:[]) && !detalle.is_a?(String) }
    factura_ids  = detalles.map { |detalle| detalle[:cabecera_factura_id] }.reject(&:blank?).map(&:to_i).uniq.sort
    clientes_ids = CabeceraFactura.where(id: factura_ids).pluck(:cliente_id)
    clientes_ids = (clientes_ids + [params[:cliente_id]]).reject(&:blank?).map(&:to_i).uniq.sort

    Cliente.where(id: clientes_ids).order(:id).lock.pluck(:id)
    CabeceraFactura.where(id: factura_ids).order(:id).lock.pluck(:id)
    SecuenciaFactura.where(tipo_factura_id: 17).order(:id).lock.pluck(:id)
  end

  # =========================================================================================================================================================
  def self.filtrarRecibos(arg, params)
    res = Response.new(params)

    recibos = RecibosIngreso
    .joins("inner join detalle_recibos on recibos_ingresos.id = detalle_recibos.recibos_ingreso_id")
    .joins("inner join cabecera_facturas on cabecera_facturas.id = detalle_recibos.cabecera_factura_id")
    .joins("inner join clientes on clientes.id = recibos_ingresos.cliente_id")
    .where("lower(recibos_ingresos.numero_recibo || ' ' || clientes.nombre || ' ' || clientes.apellido || ' ' || cabecera_facturas.numero_comprobante) like lower('%#{arg}%') AND recibos_ingresos.estado = true")
    .group("recibos_ingresos.id")
    .order("recibos_ingresos.id DESC")

    if recibos.length > 0
      res.set_data(recibos, {all: true}, RecibosIngreso.models_includes)
    else
      cantidad_registros = RecibosIngreso.where({estado: true}).count
      res.add_msg(cantidad_registros == 0 ? "No existen recibos de ingresos registrados." : "No existen recibos con las especificaciones introducidas")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ===================================================================================================================================================

  def self.puedeAnular(params)
    res                 = Response.new
    last_cuadre         = CuadreCaja.all.last

    last_recibo         = DetalleRecibo.get_last_recibo_by_cabecera_factura(params["id"])
    recibo_id           = params["tipo"] === "by_factura" ? last_recibo.recibos_ingreso_id : params["id"]
    @recibo_a_anular    = RecibosIngreso.find_by_id(recibo_id)

    if !@recibo_a_anular.nil?
      if last_cuadre.nil? || comparar_fecha(@recibo_a_anular.fecha_equivalente.to_s, last_cuadre[:created_at].to_s, ">=")

        if params["tipo"] === 'by_factura'
          if last_recibo.nil? || (!last_recibo.nil? && !last_recibo.is_ultimo)
            res.add_msg("Solo puede anular el último recibo realizado a esta factura.")
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end
        elsif params["tipo"] === 'by_id'
          unless @recibo_a_anular.detalle_recibos.all? { |detalle| detalle.is_ultimo }
            res.add_msg("Solo puede anular el último recibo realizado a una factura, este recibo contiene una o varias facturas que tienen recibos mas recientes.")
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end
        end

      else
        res.add_msg("El recibo no puede ser anulado, por que no es del dia de hoy.")
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    else
      res.add_msg("Error buscando el recibo de ingreso solicitado.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ===================================================================================================================================================

  def self.revertirRecibo(params)
    res                   = Response.new
    RecibosIngreso.transaction do

      res_valid           = RecibosIngreso.puedeAnular(params)
      if res_valid.status_valid
        res_valid         = @recibo_a_anular.procesoRevertirRecibo

        if res_valid.status_valid && @recibo_a_anular.destroy
          msg             = params["tipo"] === "by_factura" ? "Ultima transacción revertida correctamente." : "Recibo de ingreso anulado correctamente."
          res.add_msg(msg)
        else
          res.add_msgs(res_valid.get_msgs)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

      else
        res.add_msgs(res_valid.get_msgs)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      raise ActiveRecord::Rollback unless res.status_valid
    end

    return res
  end



  # ===================================================================================================================================================

  def procesoRevertirRecibo
    res_valid     = Response.new

    self.detalle_recibos.each  do |item|
      res_temp    = RecibosIngreso.revertirReciboDetalle(item, self)
      return res_temp unless res_temp.status_valid
    end

    return res_valid
  end

  # ===================================================================================================================================================

  def self.revertirReciboDetalle(detalle, recibo)
    res = Response.new

    cabecera_factura = detalle.cabecera_factura

    obj                       = { balance: detalle["balance_anterior_factura"] }
    obj["fecha_completada"]   = nil   if cabecera_factura.fecha_completada
    obj["pagada"]             = false if cabecera_factura.pagada

    if cabecera_factura.update(obj)

      monto_recibo = (detalle["deposito"] || 0) + (detalle["mora"] || 0)
      resultCliente           = Cliente.calculate_balance_cliente(recibo.cliente_id, monto_recibo, "+")
      unless resultCliente.status_valid
        res.add_msg(resultCliente.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

    else
      res.add_msgs(cabecera_factura.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end
end
