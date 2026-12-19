class RecibosIngreso < ApplicationRecord
  belongs_to :tipo_factura
  belongs_to :user
  belongs_to :cliente

  has_many :detalle_recibos, dependent: :destroy
  has_many :metodos_de_pago, as: :metodo_de_pago_able, class_name: 'MetodoDePago', dependent: :destroy
  has_many :aplicaciones_recibo_divisas, class_name: 'AplicacionReciboDivisa', dependent: :restrict_with_error
  has_many :tenders_recibo_divisas, class_name: 'TenderReciboDivisa', dependent: :restrict_with_error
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
		:contabilizacion_automatica_procesada,
		]
		return includes
	end

  # =========================================================================================================================================================
  def self.create_update_recibo(params, is_save=false)
    res                            = Response.new
    tipo_factura_id = TipoFacturaManagement.get_by_key(TiposFacturasKey.recibo_ingreso)&.id
    unless tipo_factura_id
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg('No se encontró el tipo de factura para generar el número del recibo.')
      return res
    end

    RecibosIngreso.transaction do

      recibo                       = RecibosIngreso.where(:id => params[:id]).first_or_initialize
      if recibo.persisted? && ContabilizacionAutomatica.where(
        evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: recibo.id, estado: 'procesada'
      ).exists?
        res.add_msg('El recibo ya tiene un asiento contabilizado y no se puede editar; reviértalo mediante el flujo contable correspondiente.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      today_cuadre                 = CuadreCaja.blocks_documents_today?

      # Despues de un cuadre cerrado, recibos/facturas/notas comparten
      # CalendarEvent.next_working_day_after para saltar domingos y dias no laborables.
      fecha_equivalente            = fecha_efectiva_para(params, today_cuadre: today_cuadre)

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
      recibo.forma_pago            = MetodoDePago.resumen(pagos)
      recibo.tipo_factura_id       = params[:tipo_factura_id]
      recibo.devuelta              = params[:devuelta]
      recibo.bruto                 = params[:bruto]
      recibo.mora                  = params[:mora]
      recibo.total                 = params[:total]
      recibo.devuelta              = params[:devuelta]
      recibo.balance_cliente       = params[:balance_cliente]
      recibo.estado                = params.has_key?(:estado) ? params[:estado] : true

      res_valid = bloquear_facturas_recibo!(params[:detalle_recibos], recibo.cliente_id, pagos: pagos)
      unless res_valid.status_valid
        res.add_msgs(res_valid.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
        return res
      end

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
        if recibo.errors.empty? && (!is_save || (is_save && recibo.save!))
          MetodoDePago.reemplazar!(recibo, pagos)

          res_valid                = updateSecuencias(tipo_factura_id)

          contabilizacion_exitosa = true
          mensajes_contabilidad = begin
          res_valid.status_valid ? contabilizar_recibo_si_aplica!(recibo, pagos_fx: pagos, distribuciones_fx: params[:distribuciones_fx]) : []
          rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
            Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
            Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
            Contabilidad::AsientosAutomaticos::PeriodoCerradoError,
            Contabilidad::AsientosAutomaticos::ErrorPersistencia,
            Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
            ActiveRecord::RecordInvalid,
            ArgumentError => error
            contabilizacion_exitosa = false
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
  end

  def self.fecha_efectiva_para(params, today_cuadre: CuadreCaja.blocks_documents_today?)
    fecha = params[:fecha_equivalente] || params['fecha_equivalente']
    return FechaOperativa.en_zona(fecha) if fecha.present?

    today_cuadre ? CabeceraFactura.calculateNextDay : DateTime.now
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

  def self.puedeAnular(params)
    res                 = Response.new
    last_cuadre         = CuadreCaja.all.last

    last_recibo         = DetalleRecibo.get_last_recibo_by_cabecera_factura(params[:id])
    recibo_id           = params[:tipo] === 'by_factura' ? last_recibo.recibos_ingreso_id : params[:id]
    @recibo_a_anular    = RecibosIngreso.find_by_id(recibo_id)

    if !@recibo_a_anular.nil?
      if last_cuadre.nil? || comparar_fecha(@recibo_a_anular.fecha_equivalente.to_s, last_cuadre[:created_at].to_s, ">=")

        if params[:tipo] === 'by_factura'
          if last_recibo.nil? || (!last_recibo.nil? && !last_recibo.is_ultimo)
            res.add_msg('Solo puede anular el último recibo realizado a esta factura.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end
        elsif params[:tipo] === 'by_id'
          unless @recibo_a_anular.detalle_recibos.all? { |detalle| detalle.is_ultimo }
            res.add_msg('Solo puede anular el último recibo realizado a una factura, este recibo contiene una o varias facturas que tienen recibos mas recientes.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end
        end

      else
        res.add_msg('El recibo no puede ser anulado, por que no es del dia de hoy.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    else
      res.add_msg('Error buscando el recibo de ingreso solicitado.')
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
        if ContabilizacionAutomatica.where(
          evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: @recibo_a_anular.id, estado: 'procesada'
        ).exists?
          res_valid.add_msg('El recibo ya tiene un asiento contabilizado; debe revertirse mediante un asiento compensatorio antes de anularlo.')
          res_valid.set_status(HTTP_STATUS_CODE[:conflict])
        else
          res_valid         = @recibo_a_anular.procesoRevertirRecibo
        end

        if res_valid.status_valid && @recibo_a_anular.destroy
          msg             = params[:tipo] === 'by_factura' ? 'Ultima transacción revertida correctamente.' : 'Recibo de ingreso anulado correctamente.'
          res.add_msg(msg)
        else
          res.add_msgs(res_valid.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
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

    obj                       = { balance: detalle['balance_anterior_factura'] }
    obj['fecha_completada']   = nil   if cabecera_factura.fecha_completada
    obj['pagada']             = false if cabecera_factura.pagada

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
end
