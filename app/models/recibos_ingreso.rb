class RecibosIngreso < ApplicationRecord
  belongs_to :tipo_factura
  belongs_to :user
  belongs_to :cliente

  has_many :detalle_recibos, dependent: :destroy
  has_many :metodos_de_pago, as: :metodo_de_pago_able, class_name: 'MetodoDePago', dependent: :destroy
  has_many :aplicaciones_recibo_divisas, class_name: 'AplicacionReciboDivisa', dependent: :restrict_with_error
  has_many :tenders_recibo_divisas, class_name: 'TenderReciboDivisa', dependent: :restrict_with_error
  has_many :cheques_recibidos, class_name: 'ChequeRecibido', dependent: :restrict_with_error
  has_many :distribuciones_tenders_aplicaciones_divisas,
    class_name: 'DistribucionTenderAplicacionDivisa', dependent: :restrict_with_error
  has_one :contabilizacion_automatica_procesada,
    -> { where(evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', estado: 'procesada') },
    class_name: 'ContabilizacionAutomatica', foreign_key: :origen_id
  has_one :reversion_contable, class_name: 'ReversionReciboIngreso', dependent: :restrict_with_error

  has_many :incidencias, :as => :origen, dependent: :destroy, class_name: 'Incidencia'

  before_destroy :proteger_recibo_contabilizado
  before_update :proteger_snapshot_fx_recibo
  before_update :proteger_liquidacion_tarjeta
  before_destroy :proteger_liquidacion_tarjeta

  def proteger_liquidacion_tarjeta
    LiquidacionTarjeta.bloquear_origen!('RecibosIngreso', id)
  rescue ArgumentError => error
    errors.add(:base, error.message)
    throw(:abort)
  end

  validates :total,    presence: { :message => 'El recibo no esta completado.' }, numericality: { greater_than: 0, :message => 'El total del recibo debe de ser mayor a 0.' }

  # =========================================================================================================================================================

	def self.models_includes
		includes = [
			{user: :documentos_de_identidad},
			{cliente: :documentos_de_identidad},
			:tipo_factura,
		{detalle_recibos: [:recibos_ingreso, :cabecera_factura]},
		:metodos_de_pago,
			:cheques_recibidos,
		:contabilizacion_automatica_procesada,
		]
		return includes
	end

  # =========================================================================================================================================================
  def self.create_update_recibo(params, is_save=false, solicitud_controlado: false, configuracion_verificada: false, &fallo_contable)
    if is_save && !solicitud_controlado && params[:idempotency_key].present?
      return Contabilidad::SolicitudesRecibosPendientes.new.crear!(params: params, actor: User.find(get_current_user[:id]))
    end
    res                            = Response.new
    tipos_recibo = TipoFactura.where(key: TiposFacturasKey.recibo_ingreso).limit(2).pluck(:id)
    tipo_factura_id = tipos_recibo.one? ? tipos_recibo.first : nil
    unless tipo_factura_id
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg('No se encontró el tipo de factura para generar el número del recibo.')
      return res
    end
    # Estructura del cuerpo e ids enteros estrictos, antes de bloquear nada.
    error_contrato                 = CobroValidator.preparar(params, tipo_recibo_id: tipo_factura_id)
    return error_contrato if error_contrato

    # Configuración de mora (Firebase): lectura de red FUERA de la transacción y de los locks; sin escritura si falla.
    error_configuracion            = MoraConfiguracion.verificar_cobro(params, params[:empresa_id]) unless configuracion_verificada
    return error_configuracion if error_configuracion

    RecibosIngreso.transaction(requires_new: true) do
      # Orden de locks único: clientes -> facturas (por id) -> secuencia. Los balances se re-leen bajo lock.
      if bloquear_para_cobro(params, tipo_factura_id).empty?
        res.add_msg('No existe la secuencia de recibos; contacte a soporte.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      recibo                       = RecibosIngreso.where(:id => params[:id]).first_or_initialize
      if recibo.persisted? && ContabilizacionAutomatica.where(
        evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: recibo.id, estado: 'procesada'
      ).exists?
        res.add_msg('El recibo ya tiene un asiento contabilizado y no se puede editar; reviértalo mediante el flujo contable correspondiente.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      fecha_equivalente = CajaOperativa.fecha_documento
      fecha_esperada_fx = params[:fecha_esperada_fx] || params['fecha_esperada_fx']
      if fecha_esperada_fx.present? && Date.iso8601(fecha_esperada_fx.to_s) != fecha_equivalente.to_date
        res.add_msg('La fecha operativa cambió. Vuelva a confirmar los datos del recibo FX.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        raise ActiveRecord::Rollback
      end

      recibo.user_id               = get_current_user[:id]
      recibo.fecha_equivalente     = fecha_equivalente
      recibo.numero_recibo         = SecuenciaFactura.find_secuencia(tipo_factura_id)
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
      recibo.devuelta              = params[:devuelta]
      recibo.bruto                 = params[:bruto]
      recibo.mora                  = params[:mora]
      recibo.total                 = params[:total]
      recibo.devuelta              = params[:devuelta]
      recibo.estado                = params.has_key?(:estado) ? params[:estado] : true

      res_valid = bloquear_facturas_recibo!(params[:detalle_recibos], recibo.cliente_id, pagos: pagos)
      unless res_valid.status_valid
        res.add_msgs(res_valid.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
        return res
      end
      # balance_cliente lo define el servidor tras aplicar los detalles (ver mas abajo); el valor enviado por el cliente se ignora.
      recibo.balance_cliente       = nil

			recibo.valid?
      recibo.errors.delete(:total)

      dependencias = [
        {modelo: DetalleRecibo,  key_object: 'detalle_recibos',  padre: recibo},
        {modelo: Incidencia,     key_object: 'incidencias',      padre: recibo},
      ]

      devoluciones = []

      res = crear_actualizar_dependencias(dependencias, params) { |key_object, dependencia_data|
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

          res_valid                = updateSecuencias(tipo_factura_id)

          contabilizacion_exitosa = true
          mensajes_contabilidad = begin
          if res_valid.status_valid
            if params[:cheques_recibidos].present? && system_has_contabilidad != true
              raise Contabilidad::ChequesRecibidos::Error, 'El registro de cheques requiere contabilidad activa.'
            end
            mensajes = contabilizar_recibo_si_aplica!(recibo, pagos_fx: pagos, distribuciones_fx: params[:distribuciones_fx])
            Contabilidad::ChequesRecibidos.capturar!(recibo: recibo, atributos: params[:cheques_recibidos], actor: User.find(get_current_user[:id])) if system_has_contabilidad == true
            mensajes
          else
            []
          end
          rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
            Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
            Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
            Contabilidad::AsientosAutomaticos::PeriodoCerradoError,
            Contabilidad::AsientosAutomaticos::ErrorPersistencia,
            Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
            ActiveRecord::RecordInvalid,
            Contabilidad::ChequesRecibidos::Error, ArgumentError => error
            contabilizacion_exitosa = false
            fallo_contable&.call(error.message)
            res.add_msg("No se pudo contabilizar el recibo; la operación fue revertida. #{error.message}")
            res.set_status(HTTP_STATUS_CODE[:conflict])
            res_valid.set_status(HTTP_STATUS_CODE[:conflict])
            transaction_rollback
            []
          end

          if res_valid.status_valid && contabilizacion_exitosa
            data = {"recibo": RecibosIngresoSerializer.to_hash(recibo, { all: true }) }
            data = { **data, "devoluciones": devoluciones } unless devoluciones.blank?

            res.set_data(data)
            action = params[:id] ? 'actualizado' : 'creado'
            res.add_msg("Recibo #{action} correctamente.")
            res.add_msgs(mensajes_contabilidad)

          else
            res.add_msgs(res_valid.get_msgs.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end

        else
          res.add_msgs(recibo.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
      end

      transaction_rollback if !recibo.errors.empty? || !res.status_valid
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
  def self.bloquear_para_cobro(params, tipo_factura_id = nil)
    tipo_factura_id ||= TipoFacturaManagement.get_by_key(TiposFacturasKey.recibo_ingreso)&.id
    detalles    = Array(params[:detalle_recibos]).select { |detalle| detalle.respond_to?(:[]) && !detalle.is_a?(String) }
    factura_ids = detalles.map { |detalle| detalle[:cabecera_factura_id] }.reject(&:blank?).map(&:to_i).uniq.sort

    bloquear_clientes_y_facturas(params[:cliente_id], factura_ids)
    SecuenciaFactura.por_tipo(tipo_factura_id).lock.pluck(:id)
  end

  # Tramo común de cobro y anulación: clientes (por id) y luego facturas (por id).
  def self.bloquear_clientes_y_facturas(cliente_id, factura_ids)
    factura_ids  = factura_ids.reject(&:blank?).map(&:to_i).uniq.sort
    clientes_ids = (CabeceraFactura.where(id: factura_ids).pluck(:cliente_id) + [cliente_id]).reject(&:blank?).map(&:to_i).uniq.sort

    Cliente.where(id: clientes_ids).order(:id).lock.pluck(:id)
    CabeceraFactura.where(id: factura_ids).order(:id).lock.pluck(:id)
  end

  # La vista previa consulta la misma fecha que se asignará al guardar bajo el lock de caja.
  def self.fecha_efectiva_para(_params = nil)
    CajaOperativa.fecha_documento
  end

  # =========================================================================================================================================================
  def self.filtrarRecibos(arg, params)
    res = Response.new(params)

    recibos = RecibosIngreso
    .joins('inner join detalle_recibos on recibos_ingresos.id = detalle_recibos.recibos_ingreso_id')
    .joins('inner join cabecera_facturas on cabecera_facturas.id = detalle_recibos.cabecera_factura_id')
    .joins('inner join clientes on clientes.id = recibos_ingresos.cliente_id')
    .where("lower(recibos_ingresos.numero_recibo || ' ' || clientes.nombre || ' ' || clientes.apellido || ' ' || cabecera_facturas.numero_comprobante) LIKE lower(?) AND recibos_ingresos.estado = ?", "%#{RecibosIngreso.sanitize_sql_like(arg.to_s.strip)}%", true)
    .group('recibos_ingresos.id')
    .order('recibos_ingresos.id DESC')

    if recibos.exists?
      res.set_data(recibos, {all: true}, RecibosIngreso.models_includes)
    else
      cantidad_registros = RecibosIngreso.where({estado: true}).count
      res.add_msg(cantidad_registros == 0 ? 'No existen recibos de ingresos registrados.' : 'No existen recibos con las especificaciones introducidas')
      res.set_empty_collection_status(cantidad_registros)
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

    if cabecera_factura.es_apertura_auxiliar?
      res.add_msg('El recibo de apertura requiere reversión contable del auxiliar histórico.')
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

  private_class_method def self.contabilizar_recibo_si_aplica!(recibo, pagos_fx: [], distribuciones_fx: nil)
    return [] unless system_has_contabilidad == true

    fecha = recibo.fecha_equivalente&.to_date
    raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['El recibo no tiene una fecha efectiva válida para contabilizar.'] unless fecha

    facturas_fx = recibo.detalle_recibos.includes(:cabecera_factura).filter_map do |detalle|
      factura = detalle.cabecera_factura
      factura if factura_fx_en_recibo?(factura)
    end
    if facturas_fx.any?
      if facturas_fx.length != recibo.detalle_recibos.size
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['No mezcle facturas locales y extranjeras en un recibo FX.']
      end
      begin
        asiento = Contabilidad::MonedaExtranjera::CobroRecibo.new.procesar!(recibo: recibo, pagos_fx: pagos_fx, distribuciones_fx: distribuciones_fx)
      rescue Contabilidad::MonedaExtranjera::CobroRecibo::Error => error
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, [error.message]
      end
      return ["Asiento automático ##{asiento.id} creado para el cobro FX del recibo de ingreso."]
    end

    plantillas = PlantillaAsientoAutomatico.vigente('recibo_ingreso', fecha).limit(2).to_a
    if plantillas.empty?
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['No hay una plantilla publicada y vigente para contabilizar el recibo de ingreso. Configure y publique recibo_ingreso antes de registrar cobros.']
    end
    if plantillas.length > 1
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Hay más de una plantilla publicada y vigente para el recibo de ingreso.']
    end

    previsualizador = Contabilidad::AsientosAutomaticos::Previsualizador.new
    previsualizacion = previsualizador.previsualizar_recibo(plantilla: plantillas.first, recibo: recibo)
    unless previsualizacion[:puede_contabilizar]
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, [previsualizacion[:bloqueo]]
    end

    contexto = {
      tercero: recibo.cliente,
      entidad: recibo.cliente,
      detalles: recibo.detalle_recibos.includes(:cabecera_factura).order(:id).to_a,
      pagos: recibo.metodos_de_pago.order(:id).to_a
    }
    propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
      plantilla: plantillas.first,
      fecha: fecha,
      evento_key: 'recibo_ingreso',
      origen_type: 'RecibosIngreso',
      origen_id: recibo.id,
      revision: 1,
      importes: { total: recibo.total },
      contexto: contexto
    )
    asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
      propuesta: propuesta,
      usuario_creador_id: recibo.user_id,
      comentario: "Recibo de ingreso ##{recibo.id}"
    )
    recibo.detalle_recibos.includes(:apertura_auxiliar_documento).each do |detalle|
      doc = detalle.apertura_auxiliar_documento
      next unless doc
      gl = asiento.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar', origen_detalle_type: 'DetalleRecibo', origen_detalle_id: detalle.id)
      doc.apertura_auxiliar_aplicaciones.create!(origen: recibo, detalle_asiento_contable: gl, evento: 'liquidacion',
        importe_divisa: detalle.deposito, importe_funcional: detalle.deposito, fecha_operacion: fecha)
    end
    ["Asiento automático ##{asiento.id} creado para el recibo de ingreso."]
  end

  private_class_method def self.bloquear_facturas_recibo!(detalles, cliente_id, pagos: [])
    res = Response.new
    aplicaciones = Array(detalles)
    if aplicaciones.empty?
      res.add_msg('El recibo debe aplicarse al menos a una factura.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    ids = aplicaciones.map do |detalle|
      detalle[:cabecera_factura_id] || detalle['cabecera_factura_id']
    end
    unless ids.all? { |id| id.to_s.match?(/\A\d+\z/) } && ids.uniq.length == ids.length
      res.add_msg('Las facturas aplicadas deben ser válidas y no repetirse en el recibo.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    Contabilidad::AdvisoryLock.acquire_cxc_fx_facturas!(ids.map(&:to_i))
    if Contabilidad::ReservaNotaCreditoVentaFx.para_facturas?(ids.map(&:to_i))
      res.add_msg('Una factura tiene una nota electrónica FX pendiente de resolución fiscal.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    facturas = CabeceraFactura.where(id: ids.map(&:to_i)).order(:id).lock.to_a
    if Contabilidad::ReemplazoFiscalElectronico.pendiente?(ids.map(&:to_i)) ||
        ReemplazoFiscalElectronico.where(factura_fiscal_id: ids.map(&:to_i)).exists?
      res.add_msg('Una factura tiene un reemplazo fiscal pendiente o es un espejo fiscal sin saldo propio.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    if Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.para_facturas?(ids.map(&:to_i))
      res.add_msg('Una factura tiene una nota electrónica local pendiente de resolución fiscal.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    unless facturas.length == ids.length && facturas.all? do |factura|
      factura.estado && factura.tipo.to_s.downcase == 'venta' && factura.cliente_id.to_s == cliente_id.to_s
    end
      res.add_msg('Cada factura aplicada debe existir, estar activa y pertenecer al cliente del recibo.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if facturas.any? { |factura| factura_fx_en_recibo?(factura) }
      unless facturas.all? { |f| factura_fx_en_recibo?(f) && f.divisa_id == facturas.first.divisa_id &&
          f.divisa_funcional_id == facturas.first.divisa_funcional_id }
        res.add_msg('Las facturas del recibo FX deben compartir la divisa original y funcional.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
      begin
        Contabilidad::FeatureGateMonedaExtranjera.asegurar_recibo_fx_habilitado!
        Contabilidad::FeatureGateMonedaExtranjera.asegurar_partida_cxc_fx_habilitada!(evento: 'cobro')
      rescue Contabilidad::FeatureGateMonedaExtranjera::Error => error
        res.add_msg(error.message)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
    end

    if facturas.any?(&:es_apertura_auxiliar?) && !facturas.all?(&:es_apertura_auxiliar?)
      res.add_msg('Liquide las aperturas en un recibo separado de las facturas ordinarias.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    if facturas.any?(&:es_apertura_auxiliar?) && system_has_contabilidad != true
      res.add_msg('Active contabilidad antes de liquidar auxiliares de apertura.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    facturas.select(&:es_apertura_auxiliar?).each do |factura|
      doc = AperturaAuxiliarDocumento.find_by(cabecera_factura_id: factura.id)
      unless doc&.aprobado? && doc.saldo[:divisa] == factura.balance.to_d.round(6)
        res.add_msg('El saldo operativo no coincide con la apertura.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
    end

    if system_has_contabilidad == true
      selector_origen = Struct.new(
        :selector_tipo, :selector_key, :orden, :plantilla_asiento_automatico, :rol_contable_semantico
      ).new('cuenta_origen', 'cuenta_por_cobrar', 0, nil, nil)
      resolver = Contabilidad::AsientosAutomaticos::CuentaResolver.new
      facturas.each do |factura|
        begin
          resolver.resolver(selector_origen, { factura_origen: factura, tercero: factura.cliente })
        rescue Contabilidad::AsientosAutomaticos::CuentaNoResueltaError => error
          res.add_msg("La factura #{factura.id} no tiene una cuenta histórica de CxC identificable; no se puede registrar este recibo contablemente. #{error.message}")
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
      end
    end
    res
  end

  private_class_method def self.factura_fx_en_recibo?(factura)
    return false unless factura&.divisa_id.present?

    divisa = factura.divisa
    divisa.blank? || !divisa.estado? || !divisa.is_principal
  end

  private def proteger_snapshot_fx_recibo
    tiene_snapshots = AplicacionReciboDivisa.exists?(recibos_ingreso_id: id) ||
      TenderReciboDivisa.exists?(recibos_ingreso_id: id)
    return unless tiene_snapshots
    cambios = changes_to_save.keys - %w[updated_at]
    return if will_save_change_to_estado? && estado == false && cambios == ['estado']

    errors.add(:base, 'El recibo tiene snapshots FX append-only y no se puede editar.')
    throw(:abort)
  end

  private def proteger_recibo_contabilizado
    return true unless ContabilizacionAutomatica.where(
      evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: id, estado: 'procesada'
    ).exists?

    errors.add(:base, 'No se puede eliminar un recibo contabilizado; debe conservarse y revertirse mediante un asiento compensatorio.')
    throw(:abort)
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
