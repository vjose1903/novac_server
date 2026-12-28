module Contabilidad
  # El documento espejo solo acredita identidad fiscal. El hecho económico permanece en el origen.
  class ReemplazoFiscalElectronico
    class Error < StandardError; end
    CAMPOS_CABECERA = %w[cliente_id tipo condicion fecha_equivalente fecha_vencimiento total_factura itbis descuento Bruto
      divisa_id total_divisa_decimal total_funcional_decimal itbis_funcional_decimal descuento_funcional_decimal
      tasa_cambio_id tasa_aplicada tasa_fecha_aplicada divisa_codigo_snapshot divisa_funcional_id
      divisa_funcional_codigo_snapshot fuente_tasa_fx configuracion_moneda_extranjera_id configuracion_moneda_extranjera_version].freeze
    CAMPOS_DETALLE = %w[articulo_id codigo unidad cantidad cantidad_en_unidades total itbis precio costo descuento_valor
      descuento_porciento calcular_saco calcular_itbis_snapshot is_devuelto is_defectuoso total_divisa_decimal
      itbis_divisa_decimal descuento_divisa_decimal total_funcional_decimal itbis_funcional_decimal descuento_funcional_decimal].freeze

    def self.configurar!(atributos:, actor:)
      activo!(actor)
      fecha = Date.iso8601(atributos.fetch(:vigente_desde).to_s)
      raise Error, 'La vigencia debe comenzar el primer día del mes actual o posterior.' unless fecha.day == 1 && fecha >= Date.current.beginning_of_month
      ConfiguracionReemplazoFiscal.transaction do
        AdvisoryLock.acquire!('configuracion-reemplazo-fiscal')
        anterior = ConfiguracionReemplazoFiscal.order(version: :desc).first
        raise Error, 'La vigencia debe ser posterior a la última versión.' if anterior && fecha <= anterior.vigente_desde
        ConfiguracionReemplazoFiscal.create!(atributos.merge(vigente_desde: fecha, version: (anterior&.version || 0) + 1, actor: actor))
      end
    rescue KeyError, Date::Error, ActiveRecord::RecordInvalid => e
      raise Error, e.message
    end

    def self.activo!(actor)
      raise Error, 'Se requiere un usuario activo.' unless actor&.id && User.exists?(id: actor.id, estado: true)
    end

    def self.datos!(clave, motivo)
      clave, motivo = clave.to_s.strip, motivo.to_s.strip
      raise Error, 'Indique clave y motivo válidos.' if clave.blank? || clave.length > 128 || motivo.blank? || motivo.length > 1000
      [clave, motivo]
    end

    def self.economico(factura)
      { 'cabecera' => factura.attributes.slice(*CAMPOS_CABECERA).as_json,
        'detalles' => factura.detalle_facturas.order(:id).map { |d| d.attributes.slice(*CAMPOS_DETALLE).as_json },
        'pagos' => factura.metodos_de_pago.order(:id).map { |p| p.attributes.slice('forma_pago', 'monto').as_json } }
    end

    def self.origen_valido!(f)
      raise Error, 'Solo se admite una venta local a crédito del día, en moneda funcional, sin vínculos ni aplicaciones.' unless
        f.estado? && f.tipo == 'venta' && f.condicion == 'Crédito' && f.serie == SerieFactura.normal &&
        !f.is_external? && !f.is_adelantada? && !f.is_nota? && !f.is_viaje? && !f.is_ncf_modificado? &&
        f.pre_factura.blank? && f.cotizacion.blank? && f.divisa&.is_principal? && f.fecha_equivalente&.to_date == Date.current &&
        %w[factura_de_credito_fiscal factura_de_consumo].include?(f.tipo_factura&.key) &&
        f.balance.to_d == f.total_factura.to_d && !f.pagada? && !f.detalle_recibos.exists? && !f.metodos_de_pago.exists? &&
        !f.facturas_aplicadas.exists? && !f.document_reference_as_origin && !f.document_reference_as_referenced &&
        !AsignacionConduceFactura.where(detalle_factura_id: f.detalle_facturas.select(:id)).exists?
      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
        origen_id: f.id, revision: 1, estado: 'procesada')
      raise Error, 'Se requiere un asiento histórico validado de la venta.' unless posting&.procesada_historicamente? &&
        posting.cabeza_asiento_contable&.estado? && posting.cabeza_asiento_contable.is_validated?
      raise Error, 'La venta tiene aplicaciones contables posteriores.' if RetencionAplicadaContable.activas.exists?(cabecera_factura_id: f.id) ||
        AjusteCobroContable.activas.exists?(cabecera_factura_id: f.id) || AplicacionAnticipoContable.exists?(cabecera_factura_id: f.id)
    end

    def self.crear!(factura_id:, clave:, motivo:, actor:)
      activo!(actor)
      raise Error, 'El reemplazo fiscal contable no está habilitado.' unless ENV.fetch('NOVAC_REEMPLAZO_FISCAL_ELECTRONICO_HABILITADO', 'false') == 'true'
      clave, motivo = datos!(clave, motivo)
      ruta = job_id = nil
      resultado = CabeceraFactura.transaction do
        Inventario::Ledger.lock!
        AdvisoryLock.acquire!("reemplazo-fiscal:#{clave}")
        AdvisoryLock.acquire!('registro-fiscal')
        existente = ::ReemplazoFiscalElectronico.find_by(clave: clave)
        if existente
          raise Error, 'La clave ya se utilizó con otros datos.' unless existente.factura_origen_id == factura_id.to_i && existente.actor_id == actor.id && existente.motivo == motivo
          next existente
        end
        AdvisoryLock.acquire_cxc_fx_facturas!([factura_id])
        cliente_id = CabeceraFactura.where(id: factura_id).pick(:cliente_id)
        Cliente.lock.find(cliente_id)
        origen = CabeceraFactura.lock.find(factura_id)
        origen_valido!(origen)
        raise Error, 'Ya existe un reemplazo pendiente o aplicado.' if bloqueada?([origen.id])
        raise Error, 'La factura tiene evidencia fiscal registrada; revise su rectificación fiscal antes de reemplazar.' if
          EvidenciaFiscal.exists?(documento_type: 'CabeceraFactura', documento_id: origen.id)
        fecha = Date.current
        PeriodoFiscal.with_open_period_for!(fecha)
        config = ConfiguracionReemplazoFiscal.where('vigente_desde <= ?', Date.current).order(version: :desc).first
        raise Error, 'No existe política vigente de reemplazo fiscal.' unless config
        raise Error, 'El servicio electrónico debe estar habilitado.' unless CabeceraFactura.send(:dgii_microservice_enabled?)
        CabeceraFactura.setup_replacement_context_for_accounting!(origen)
        tipo = CabeceraFactura.dgii_creation_context[:tipo_de_factura]
        raise Error, 'No existe comprobante electrónico equivalente.' unless tipo&.serie == 'electronica' &&
          %w[factura_de_credito_fiscal factura_de_consumo].include?(tipo.key) && CabeceraFactura.dgii_creation_context[:tipo_de_documento]
        params = { tipo: 'venta', tipo_factura_id: tipo.id, serie: SerieFactura.electronica,
          FACTURA_DE: CabeceraFactura.dgii_creation_context[:tipo_de_documento].id }
        secuencias = CabeceraFactura.find_secuencias(params)
        raise Error, secuencias.get_msgs.to_a.join(' ') unless secuencias.status_valid
        datos = secuencias.get_data
        espejo = CabeceraFactura.send(:build_factura_remplazo, origen, datos, params)
        espejo.assign_attributes(dgii_send_status: nil, dgii_fiscal_status: nil, dgii_sequence_status: nil,
          dgii_contingency: false, trackId: nil, security_code: nil, xml_file_name: nil,
          qr_url_dgii: nil, fecha_hora_firma: nil, is_aceptada: nil, dgii_message: nil,
          is_ncf_modificado: false, identificador: nil)
        espejo.estado = false
        espejo.balance = 0
        espejo.pagada = false
        espejo.save!
        DocumentReference.create!(document_origin: origen, document_referenced: espejo,
          referenced_by_id: actor.id, referenced_at: Time.current)
        espejo.reload
        raise Error, 'El espejo difiere económicamente del origen.' unless economico(espejo) == economico(origen)
        res = CabeceraFactura.send(:procesar_dgii, espejo, datos)
        raise Error, res.get_msgs.to_a.join(' ') unless res.status_valid
        ctx = CabeceraFactura.dgii_creation_context
        job_id, ruta = ctx[:dgii_send_job_id], ctx[:dgii_route]
        job = DgiiSendJob.find(job_id)
        ctx[:increment_secuencia_comprobante] = true
        res = CabeceraFactura.update_secuencias(datos)
        raise Error, res.get_msgs.to_a.join(' ') unless res.status_valid
        snapshot = { 'origen_id' => origen.id, 'ncf_origen' => origen.numero_comprobante, 'ncf_fiscal' => espejo.numero_comprobante,
          'saldo_origen' => origen.balance.to_s, 'economico' => economico(origen), 'payload_sha256' => Inventario::Ledger.fingerprint(job.payload), 'config_id' => config.id }
        ::ReemplazoFiscalElectronico.create!(factura_origen: origen, factura_fiscal: espejo, configuracion_reemplazo_fiscal: config,
          actor: actor, clave: clave, motivo: motivo, fecha_contable: fecha, estado: 'pendiente', snapshot: snapshot, huella: Inventario::Ledger.fingerprint(snapshot))
      end
      if job_id
        DgiiSendWorker.process_direct_initial_job!(job_id) if ruta == :direct
        DgiiSendWorker.prepare_contingency_initial_job!(job_id) if ruta == :contingency_prepare
        begin
          reconciliar!(resultado.id)
        rescue StandardError => error
          ::ReemplazoFiscalElectronico.where(id: resultado.id, estado: 'pendiente').update_all(
            ultimo_error: error.message.to_s.truncate(255), updated_at: Time.current)
        end
      end
      resultado.reload
    ensure
      CabeceraFactura.dgii_creation_context.clear
    end

    def self.bloqueada?(ids)
      ::ReemplazoFiscalElectronico.where(factura_origen_id: ids, estado: %w[pendiente aplicado]).exists?
    end

    def self.pendiente?(ids)
      ::ReemplazoFiscalElectronico.where(factura_origen_id: ids, estado: 'pendiente').exists?
    end

    def self.reconciliar!(id)
      ::ReemplazoFiscalElectronico.transaction do
        Inventario::Ledger.lock!
        r = ::ReemplazoFiscalElectronico.lock.find(id)
        next unless r.estado == 'pendiente'
        AdvisoryLock.acquire_cxc_fx_facturas!([r.factura_origen_id])
        origen = CabeceraFactura.lock.find(r.factura_origen_id)
        espejo = CabeceraFactura.lock.find(r.factura_fiscal_id)
        job = DgiiSendJob.lock.find_by(document_type: 'CabeceraFactura', document_id: espejo.id)
        next unless job&.stage == 'resolved' && job.status == job.fiscal_status && job.encf == espejo.numero_comprobante &&
          espejo.dgii_fiscal_status == job.fiscal_status && Array(job.track_ids).size <= 1
        snapshot = { 'origen_id' => origen.id, 'ncf_origen' => origen.numero_comprobante, 'ncf_fiscal' => espejo.numero_comprobante,
          'saldo_origen' => origen.balance.to_s, 'economico' => economico(origen), 'payload_sha256' => Inventario::Ledger.fingerprint(job.payload),
          'config_id' => r.configuracion_reemplazo_fiscal_id }
        raise Error, 'El origen cambió o tiene aplicaciones posteriores.' unless origen.estado? && !origen.pagada? &&
          !origen.detalle_recibos.exists? && !origen.facturas_aplicadas.exists?
        raise Error, 'El reemplazo no coincide con su evidencia histórica.' unless snapshot == r.snapshot &&
          Inventario::Ledger.fingerprint(snapshot) == r.huella && economico(espejo) == economico(origen) &&
          espejo.document_reference_as_referenced&.document_origin_id == origen.id
        if job.fiscal_status == 'rejected'
          r.update!(estado: 'rechazado', resuelto_at: Time.current, ultimo_error: nil)
        elsif job.fiscal_status == 'accepted_conditional'
          r.update!(ultimo_error: 'Se requiere aceptación definitiva.')
        elsif job.fiscal_status == 'accepted' && job.sequence_status == 'used'
          # Solo cambia la identidad fiscal; ningún asiento, saldo o movimiento físico se copia.
          origen.update_columns(is_ncf_modificado: true, updated_at: Time.current)
          r.update!(estado: 'aplicado', resuelto_at: Time.current, ultimo_error: nil)
        end
      end
    end

    def self.reconciliar_pendientes!
      ::ReemplazoFiscalElectronico.where(estado: 'pendiente').find_each do |r|
        reconciliar!(r.id)
      rescue StandardError => e
        ::ReemplazoFiscalElectronico.where(id: r.id, estado: 'pendiente').update_all(ultimo_error: e.message.to_s.truncate(255), updated_at: Time.current)
      end
    end

    def self.reconsultar!(id:, clave:, motivo:, actor:)
      activo!(actor)
      clave, motivo = datos!(clave, motivo)
      ::ReemplazoFiscalElectronico.transaction do
        AdvisoryLock.acquire!("reconsulta-reemplazo:#{clave}")
        r = ::ReemplazoFiscalElectronico.lock.find(id)
        previa = ReconsultaReemplazoFiscal.find_by(clave: clave)
        if previa
          raise Error, 'La clave ya se utilizó con otros datos.' unless previa.reemplazo_fiscal_electronico_id == r.id && previa.actor_id == actor.id && previa.motivo == motivo
          next previa
        end
        job = DgiiSendJob.lock.find_by(document_type: 'CabeceraFactura', document_id: r.factura_fiscal_id)
        raise Error, 'Solo se admite reconsulta de una aceptación condicional verificable.' unless r.estado == 'pendiente' &&
          job&.stage == 'resolved' && job.status == 'accepted_conditional' && job.fiscal_status == 'accepted_conditional' &&
          job.sequence_status == 'used' && job.encf == r.factura_fiscal.numero_comprobante && Array(job.track_ids).size <= 1
        evidencia = ReconsultaReemplazoFiscal.create!(reemplazo_fiscal_electronico: r, actor: actor, clave: clave, motivo: motivo, encf: job.encf)
        job.update!(status: 'unknown', stage: 'reconcile', resolved_at: nil, next_attempt_at: Time.current,
          last_error_code: 'ACCOUNTING_REQUERY_REQUESTED', last_error_message: 'Reconsulta solicitada sin retransmisión.')
        evidencia
      end
    end

    def self.ncf_vigente(factura)
      r = ::ReemplazoFiscalElectronico.find_by(factura_origen_id: factura.id, estado: 'aplicado')
      r ? r.factura_fiscal.numero_comprobante : factura.numero_comprobante
    end
  end
end
