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
    # Estructura del cuerpo e ids enteros estrictos, antes de bloquear nada.
    error_contrato                 = CobroValidator.preparar(params)
    return error_contrato if error_contrato

    # Configuración de mora (Firebase): lectura de red FUERA de la transacción y de los locks; sin escritura si falla.
    error_configuracion            = MoraConfiguracion.verificar_cobro(params, params[:empresa_id])
    return error_configuracion if error_configuracion

    RecibosIngreso.transaction do
      # Orden de locks único: clientes -> facturas (por id) -> secuencia. Los balances se re-leen bajo lock.
      if bloquear_para_cobro(params).empty?
        res.add_msg('No existe la secuencia de recibos; contacte a soporte.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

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
      # El servidor es la autoridad del cobro: valida contrato, balances, mora y totales bajo los locks, sin escribir nada.
      res_cobro                    = CobroValidator.call(params, legado: MoraConfiguracion.solicitud_legada?(params))
      return res_cobro unless res_cobro.status_valid

      recibo.forma_pago            = MetodoDePago.resumen(pagos)
      recibo.tipo_factura_id       = params[:tipo_factura_id]
      recibo.estado                = params[:estado]

      recibo.devuelta              = params[:devuelta]
      recibo.bruto                 = params[:bruto]
      recibo.mora                  = params[:mora]
      recibo.total                 = params[:total]
      # balance_cliente lo define el servidor tras aplicar los detalles (ver mas abajo); el valor enviado por el cliente se ignora.
      recibo.balance_cliente       = nil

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
        # Balance del cliente DESPUES del cobro: el persistido (ya descontado el capital de cada detalle, con la convencion
        # existente de truncado a 2 decimales de Cliente.nuevo_balance_cliente), leido en esta transaccion bajo el lock del cliente.
        recibo.balance_cliente = Cliente.where(id: recibo.cliente_id).pick(:balance)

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
  rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
    res = Response.new
    res.add_msg('No se pudo registrar el recibo porque otro proceso está usando las mismas facturas. Intente nuevamente.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return res
  end

  # Bloquea (SELECT ... FOR UPDATE) los clientes y las facturas involucradas, siempre en el mismo orden
  # (cliente primero, como delete_documentos; luego facturas ordenadas por id, luego la secuencia del recibo)
  # para evitar doble aplicación y deadlocks entre cobros concurrentes.
  def self.bloquear_para_cobro(params)
    detalles    = Array(params[:detalle_recibos]).select { |detalle| detalle.respond_to?(:[]) && !detalle.is_a?(String) }
    factura_ids = detalles.map { |detalle| detalle[:cabecera_factura_id] }.reject(&:blank?).map(&:to_i).uniq.sort

    bloquear_clientes_y_facturas(params[:cliente_id], factura_ids)
    SecuenciaFactura.por_tipo(17).lock.pluck(:id)
  end

  # Tramo común de cobro y anulación: clientes (por id) y luego facturas (por id).
  def self.bloquear_clientes_y_facturas(cliente_id, factura_ids)
    factura_ids  = factura_ids.reject(&:blank?).map(&:to_i).uniq.sort
    clientes_ids = (CabeceraFactura.where(id: factura_ids).pluck(:cliente_id) + [cliente_id]).reject(&:blank?).map(&:to_i).uniq.sort

    Cliente.where(id: clientes_ids).order(:id).lock.pluck(:id)
    CabeceraFactura.where(id: factura_ids).order(:id).lock.pluck(:id)
  end

  # =========================================================================================================================================================
  def self.filtrarRecibos(arg, params)
    res = Response.new(params)

    recibos = RecibosIngreso
    .joins("inner join detalle_recibos on recibos_ingresos.id = detalle_recibos.recibos_ingreso_id")
    .joins("inner join cabecera_facturas on cabecera_facturas.id = detalle_recibos.cabecera_factura_id")
    .joins("inner join clientes on clientes.id = recibos_ingresos.cliente_id")
    .where("lower(recibos_ingresos.numero_recibo || ' ' || clientes.nombre || ' ' || clientes.apellido || ' ' || cabecera_facturas.numero_comprobante) like lower(?) AND recibos_ingresos.estado = true", "%#{ActiveRecord::Base.sanitize_sql_like(arg.to_s)}%")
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

  # Id del recibo a anular (lectura sin lock, solo para saber qué bloquear): by_id => el recibo; by_factura => el último recibo de la factura.
  def self.recibo_id_a_anular(params)
    return params["id"].to_i if params["tipo"] === "by_id"
    return DetalleRecibo.get_last_recibo_by_cabecera_factura(params["id"].to_i)&.recibos_ingreso_id if params["tipo"] === "by_factura"

    nil
  end

  # Se evalúa BAJO lock, con el recibo y sus detalles releídos: cuadre, y que cada factura del recibo no tenga movimientos posteriores.
  def self.puedeAnular(recibo)
    res         = Response.new
    last_cuadre = CuadreCaja.all.last

    unless last_cuadre.nil? || comparar_fecha(recibo.fecha_equivalente.to_s, last_cuadre[:created_at].to_s, ">=")
      res.add_msg("El recibo no puede ser anulado, por que no es del dia de hoy.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    posteriores = recibo.detalle_recibos.reload.any? do |detalle|
      !detalle.is_ultimo || DetalleRecibo.where(cabecera_factura_id: detalle.cabecera_factura_id).where("id > ?", detalle.id).exists?
    end

    if posteriores
      res.add_msg("Solo puede anular el último recibo realizado a una factura, este recibo contiene una o varias facturas que tienen recibos mas recientes.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    res
  end

  # ===================================================================================================================================================

  # Orden de locks idéntico al cobro: clientes -> facturas (por id). La validación y la reversión se hacen bajo lock en una sola transacción.
  def self.revertirRecibo(params)
    res       = Response.new
    recibo_id = recibo_id_a_anular(params)
    previo    = recibo_id && RecibosIngreso.find_by_id(recibo_id)

    if previo.nil?
      res.add_msg("Error buscando el recibo de ingreso solicitado.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    begin
      RecibosIngreso.transaction do
        bloquear_clientes_y_facturas(previo.cliente_id, DetalleRecibo.where(recibos_ingreso_id: recibo_id).pluck(:cabecera_factura_id))

        recibo = RecibosIngreso.lock.find_by_id(recibo_id)
        if recibo.nil?
          res.add_msg("El recibo de ingreso ya fue anulado.")
          res.set_status(HTTP_STATUS_CODE[:conflict])
        else
          res_valid = puedeAnular(recibo)
          res_valid = recibo.procesoRevertirRecibo if res_valid.status_valid

          if res_valid.status_valid
            recibo.destroy!
            res.add_msg(params["tipo"] === "by_factura" ? "Ultima transacción revertida correctamente." : "Recibo de ingreso anulado correctamente.")
          else
            res.add_msgs(res_valid.get_msgs)
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end
        end

        raise ActiveRecord::Rollback unless res.status_valid
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
      res = Response.new
      res.add_msg("No se pudo anular el recibo porque otro proceso lo está usando. Intente nuevamente.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordNotDestroyed => error
      res = Response.new
      res.add_msgs(error.record.errors.to_a.presence || ["No se pudo anular el recibo."])
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ===================================================================================================================================================

  def procesoRevertirRecibo
    self.detalle_recibos.reload.order(:id).each do |item|
      res_temp = RecibosIngreso.revertirReciboDetalle(item, self)
      return res_temp unless res_temp.status_valid
    end

    Response.new
  end

  # ===================================================================================================================================================

  # Revierte INCREMENTALMENTE lo que hizo el cobro sobre el estado ACTUAL (bajo los locks de la anulación): al balance vigente de la
  # factura se le devuelve el capital cobrado (más el residuo menor a RD$1 que el cobro perdonó al llevarlo a 0). Así se conservan los
  # movimientos posteriores (notas de crédito/débito), que modifican el balance de forma incremental y no generan detalle de recibo.
  # Restaurar el balance guardado (balance_anterior_factura) los borraría. Al cliente solo se le devuelve el capital (el cobro solo le
  # restó el depósito; la mora se revierte al desaparecer el detalle). El recibo previo de la factura vuelve a ser el último.
  def self.revertirReciboDetalle(detalle, recibo)
    res              = Response.new
    cabecera_factura = CabeceraFactura.lock.find(detalle.cabecera_factura_id)

    unless cabecera_factura.estado
      res.add_msg("La factura #{cabecera_factura.numero_comprobante.presence || cabecera_factura.id} fue anulada (nota de crédito total): no se puede anular el recibo porque no hay un balance de factura al que devolver lo cobrado. No se realizó ningún cambio.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    capital   = DetalleRecibo.monto_decimal(detalle["deposito"]) || BigDecimal("0")
    perdonado = residuo_perdonado(detalle)
    nuevo     = (BigDecimal((cabecera_factura.balance || 0).to_s) + capital + perdonado).round(2)
    maximo    = balance_maximo_factura(cabecera_factura)

    if nuevo.negative? || nuevo > maximo
      res.add_msg("No se puede anular el recibo: el balance resultante de la factura #{cabecera_factura.numero_comprobante.presence || cabecera_factura.id} (#{format('%.2f', nuevo)}) excede el máximo permitido (#{format('%.2f', maximo)}), posible sobrepago o datos inconsistentes. No se realizó ningún cambio; solicite la revisión del administrador.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    obj                       = { balance: nuevo.to_f }
    obj["fecha_completada"]   = nil   if cabecera_factura.fecha_completada
    obj["pagada"]             = false if cabecera_factura.pagada

    unless cabecera_factura.update(obj)
      res.add_msgs(cabecera_factura.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    anterior = DetalleRecibo.where(cabecera_factura_id: detalle.cabecera_factura_id).where.not(id: detalle.id).order(created_at: :desc, id: :desc).first
    anterior&.update_columns(is_ultimo: true)

    capital = DetalleRecibo.monto_decimal(detalle["deposito"]) || BigDecimal("0")
    if capital.positive?
      resultCliente = Cliente.calculate_balance_cliente(cabecera_factura.cliente_id || recibo.cliente_id, capital, "+")
      unless resultCliente.status_valid
        res.add_msgs(resultCliente.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end

    return res
  end

  # Residuo (0 < r < 1) que el cobro llevó a 0 en la factura (regla de saldos menores a RD$1: payFactura). El detalle guarda el
  # balance resultante sin redondear a 0 (balance_factura), de ahí se recupera.
  def self.residuo_perdonado(detalle)
    resultante = DetalleRecibo.monto_decimal(detalle["balance_factura"]) || BigDecimal("0")
    resultante.positive? && resultante < 1 ? resultante : BigDecimal("0")
  end

  # Tope del balance: total de la factura - notas de crédito + notas de débito vigentes.
  def self.balance_maximo_factura(factura)
    total = BigDecimal(factura.total_factura.to_s)
    credito = BigDecimal(factura.get_total_modificado_por_notas(TiposNotas.credito).to_s)
    debito  = BigDecimal(factura.get_total_modificado_por_notas(TiposNotas.debito).to_s)
    (total - credito.abs + debito.abs).round(2)
  end
end
