module Contabilidad
  class ReconocimientoNotaCreditoElectronicaLocal
    class Error < StandardError; end

    def self.habilitada?
      ENV.fetch('NOVAC_NOTAS_ELECTRONICAS_LOCALES_HABILITADAS', 'false') == 'true'
    end

    def self.debito_habilitado?
      ENV.fetch('NOVAC_NOTAS_DEBITO_ELECTRONICAS_LOCALES_HABILITADAS', 'false') == 'true'
    end

    def self.alcance_nota(nota)
      return 'credito' unless nota.tipo_factura_id.to_i == TiposNotasId.debito_electronica.to_i
      ReservaNotaCreditoElectronicaLocal.find_by(nota_id: nota.id)&.configuracion_reconocimiento_nota_credito&.alcance ||
        (NotaCreditoVentaFx.aplica?(nota) ? 'debito_fx' : 'debito')
    end

    def self.configurar!(atributos:, actor:, alcance: 'credito')
      raise Error, 'Se requiere un usuario activo.' unless actor&.id && User.exists?(id: actor.id, estado: true)
      fecha = Date.iso8601(atributos.fetch(:vigente_desde).to_s)
      raise Error, 'La vigencia debe comenzar el primer día del mes actual o posterior.' unless fecha.day == 1 && fecha >= Date.current.beginning_of_month

      ConfiguracionReconocimientoNotaCredito.transaction do
        AdvisoryLock.acquire!('configuracion-reconocimiento-notas-credito')
        anterior = ConfiguracionReconocimientoNotaCredito.where(alcance: alcance).order(version: :desc).first
        raise Error, 'La vigencia debe ser posterior a la última versión.' if anterior && fecha <= anterior.vigente_desde
        ConfiguracionReconocimientoNotaCredito.create!(atributos.merge(vigente_desde: fecha,
          alcance: alcance, version: ConfiguracionReconocimientoNotaCredito.maximum(:version).to_i + 1, actor: actor))
      end
    rescue KeyError, Date::Error, ArgumentError, ActiveRecord::RecordInvalid => error
      raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : 'La configuración es inválida.'
    end

    def self.validar_solicitud!(params)
      tipo = (params[:tipo_factura_id] || params['tipo_factura_id']).to_i
      debito = tipo == TiposNotasId.debito_electronica.to_i
      filas = params[:facturas_aplicadas] || params['facturas_aplicadas']
      ids = Array(filas).filter_map { |f| f[:cabecera_factura_id] || f['cabecera_factura_id'] if f.respond_to?(:key?) }
      fx = debito && PartidaCuentaCobrarDivisa.exists?(cabecera_factura_id: ids, evento: 'factura')
      raise Error, 'La nota electrónica requiere una política aprobada y habilitada; no se reservó secuencia ni se envió la nota.' unless
        fx ? debito_fx_habilitado? : (debito ? debito_habilitado? : habilitada?)
      raise Error, 'El servicio DGII debe estar habilitado.' unless Nota.dgii_microservice_enabled?
      tipo = (params[:tipo_factura_id] || params['tipo_factura_id']).to_i
      unless (debito || tipo == TiposNotasId.credito_electronica.to_i) && filas.is_a?(Array) && filas.one? && filas.first.respond_to?(:key?)
        raise Error, 'Solo se admite una nota electrónica sobre una venta local a crédito.'
      end
      factura = CabeceraFactura.find_by(id: filas.first[:cabecera_factura_id] || filas.first['cabecera_factura_id'])
      validar_factura!(factura, cliente_id: params[:cliente_id] || params['cliente_id'], fx: fx)
    end

    def self.debito_fx_habilitado?
      ENV.fetch('NOVAC_NOTAS_DEBITO_FX_ELECTRONICAS_HABILITADAS', 'false') == 'true'
    end

    def self.validar_factura!(factura, cliente_id:, fx: false)
      unless factura && factura.tipo.to_s.casecmp('venta').zero? && factura.condicion.to_s.casecmp('Crédito').zero? &&
          factura.estado? && !factura.is_external? && !factura.is_adelantada? && !factura.is_nota? &&
          !factura.is_viaje? && factura.pre_factura.blank? && (fx ? factura.divisa&.is_principal == false : factura.divisa&.is_principal?) &&
          factura.cliente_id.to_s == cliente_id.to_s &&
          (!!PartidaCuentaCobrarDivisa.exists?(cabecera_factura_id: factura.id, evento: 'factura') == !!fx)
        raise Error, 'La factura debe ser una venta local a crédito activa, en moneda funcional, del mismo cliente.'
      end
      notas = FacturaAplicada.joins(:nota).where(cabecera_factura_id: factura.id,
        notas: { estado: true, tipo_factura_id: [TiposNotasId.credito, TiposNotasId.credito_electronica].compact })
      credito = notas.sum(:total).to_d.abs
      debitos = FacturaAplicada.joins(:nota).where(cabecera_factura_id: factura.id,
        notas: { estado: true, tipo_factura_id: [TiposNotasId.debito, TiposNotasId.debito_electronica].compact }).sum(:total).to_d.abs
      unless factura.balance.to_d.round(2) == (factura.total_factura.to_d + debitos - credito).round(2) && !factura.detalle_recibos.exists?
        raise Error, 'El saldo de la venta no concilia con sus créditos históricos o tiene cobros aplicados.'
      end
      if AsignacionConduceFactura.where(detalle_factura_id: factura.detalle_facturas.select(:id)).exists?
        raise Error, 'Este circuito requiere una venta directa sin conduces.'
      end
      if factura.serie == SerieFactura.electronica && factura.dgii_fiscal_status != 'accepted'
        raise Error, 'La factura electrónica origen requiere aceptación definitiva.'
      end
      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
        origen_id: factura.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        raise Error, 'La venta requiere un asiento histórico validado.'
      end
      true
    end

    def self.snapshot(nota, factura, config_id)
      { 'configuracion_id' => config_id, 'nota' => nota.attributes.slice(*%w[id cliente_id user_id tipo_factura_id bruto itbis total
          numero_documento numero_comprobante fecha_equivalente serie]).as_json,
        'factura' => factura.attributes.slice(*%w[id cliente_id tipo tipo_factura_id condicion divisa_id fecha_equivalente
          numero_comprobante total_factura balance estado]).as_json,
        'aplicaciones' => nota.facturas_aplicadas.order(:id).map do |a|
          { 'cabecera_factura_id' => a.cabecera_factura_id, 'total' => a.total.to_s,
            'detalles' => a.detalles_facturas_notas.order(:id).map { |d| d.attributes.slice(*%w[id detalle_factura_id articulo_id unidad
              cantidad cantidad_en_unidades total itbis itbis_real descuento descuento_real precio precio_real]).as_json } }
        end }
    end

    def self.reservar!(nota, job)
      aplicacion = nota.facturas_aplicadas.includes(:cabecera_factura).sole
      factura = aplicacion.cabecera_factura
      fx = NotaCreditoVentaFx.aplica?(nota)
      validar_factura!(factura, cliente_id: nota.cliente_id, fx: fx)
      fecha = nota.fecha_equivalente.to_date
      raise Error, 'La nota no puede preceder la factura.' if factura.fecha_equivalente.to_date > fecha
      PeriodoFiscal.with_open_period_for!(fecha)
      AdvisoryLock.acquire!('configuracion-reconocimiento-notas-credito')
      alcance = alcance_nota(nota)
      config = ConfiguracionReconocimientoNotaCredito.vigente(fecha, alcance: alcance)
      raise Error, 'No existe política vigente para la nota.' unless config
      raise Error, 'La política FX requiere autorización fiscal documentada.' if fx &&
        !(config.alcance == 'debito_fx' && config.tasa == 'historica_factura' &&
          config.representacion_fiscal == 'una_unidad_ajuste' && config.evidencia_autorizacion_fiscal.present?)
      raise Error, 'Se requiere un autor activo.' unless User.exists?(id: nota.user_id, estado: true)
      raise Error, 'Ya existe una nota pendiente para esta factura.' if para_facturas?([factura.id])
      evidencia = snapshot(nota, factura, config.id)
      evidencia['payload_dgii_sha256'] = Inventario::Ledger.fingerprint(job.payload)
      evidencia['plantilla_id'] = plantilla_id!(nota)
      ReservaNotaCreditoElectronicaLocal.create!(nota: nota, cabecera_factura: factura,
        configuracion_reconocimiento_nota_credito: config, actor_id: nota.user_id, fecha_contable: fecha,
        estado: 'pendiente', snapshot: evidencia, huella: Inventario::Ledger.fingerprint(evidencia))
    end

    def self.plantilla_id!(nota)
      if %w[debito debito_fx].include?(alcance_nota(nota))
        AsientosAutomaticos::NotaDebitoVenta.new.validar!(nota: nota)
        PlantillaAsientoAutomatico.vigente('nota_debito_venta', nota.fecha_equivalente.to_date).sole.id
      else
        AsientosAutomaticos::NotaCreditoVenta.new.send(:plantilla_vigente!, nota).id
      end
    end

    def self.para_facturas?(ids)
      ReservaNotaCreditoElectronicaLocal.where(cabecera_factura_id: ids, estado: 'pendiente').exists?
    end

    def self.nota_local?(nota)
      nota&.id && ReservaNotaCreditoElectronicaLocal.exists?(nota_id: nota.id)
    end

    def self.validar_aplicacion!(reserva, nota, job)
      factura = CabeceraFactura.lock.find(reserva.cabecera_factura_id)
      validar_factura!(factura, cliente_id: nota.cliente_id, fx: reserva.configuracion_reconocimiento_nota_credito.alcance == 'debito_fx')
      evidencia = snapshot(nota, factura, reserva.configuracion_reconocimiento_nota_credito_id)
      evidencia['payload_dgii_sha256'] = Inventario::Ledger.fingerprint(job.payload)
      evidencia['plantilla_id'] = plantilla_id!(nota)
      unless evidencia == reserva.snapshot && Inventario::Ledger.fingerprint(evidencia) == reserva.huella
        raise Error, 'La nota o la factura cambiaron desde la reserva; se requiere revisión.'
      end
      PeriodoFiscal.with_open_period_for!(reserva.fecha_contable)
    end

    def self.verificar_contabilizacion!(nota)
      debito = %w[debito debito_fx].include?(alcance_nota(nota))
      evento = ContabilizacionAutomatica.find_by(evento_key: debito ? 'nota_debito_venta' : 'nota_credito_venta', origen_type: 'Nota',
        origen_id: nota.id, revision: 1, estado: 'procesada')
      asiento = evento&.cabeza_asiento_contable
      lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'cuenta_por_cobrar')&.to_a || []
      unless evento&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? && lineas.any? &&
          lineas.all? { |l| l.tercero_type == 'Cliente' && l.tercero_id == nota.cliente_id && (debito ? l.valor_credito.to_d.zero? : l.valor_debito.to_d.zero?) } &&
          lineas.sum { |l| (debito ? l.valor_debito : l.valor_credito).to_d } == nota.total.to_d.abs *
            (alcance_nota(nota) == 'debito_fx' ? nota.facturas_aplicadas.first.cabecera_factura.tasa_aplicada.to_d : 1)
        raise Error, 'La nota no conserva un asiento validado y una CxC histórica coherente.'
      end
    end

    def self.reconsultar!(id:, clave:, motivo:, actor:)
      clave, motivo = clave.to_s.strip, motivo.to_s.strip
      raise Error, 'Indique clave y motivo válidos.' if clave.blank? || clave.length > 128 || motivo.blank? || motivo.length > 1000
      raise Error, 'Se requiere un usuario activo.' unless actor&.id && User.exists?(id: actor.id, estado: true)
      ReservaNotaCreditoElectronicaLocal.transaction do
        AdvisoryLock.acquire!("reconsulta-nota-credito-local:#{clave}")
        reserva = ReservaNotaCreditoElectronicaLocal.lock.find(id)
        existente = ReconsultaNotaCreditoLocal.find_by(clave: clave)
        if existente
          raise Error, 'La clave ya se utilizó con otros datos.' unless
            existente.reserva_nota_credito_electronica_local_id == reserva.id && existente.actor_id == actor.id && existente.motivo == motivo
          next existente
        end
        job = DgiiSendJob.lock.find_by(document_type: 'Nota', document_id: reserva.nota_id)
        unless reserva.estado == 'pendiente' && job&.stage == 'resolved' && job.status == 'accepted_conditional' &&
            job.fiscal_status == 'accepted_conditional' && job.sequence_status == 'used' && job.encf.present? &&
            job.encf == reserva.nota.numero_comprobante && Array(job.track_ids).size <= 1
          raise Error, 'Solo se puede reconsultar una aceptación condicional verificable.'
        end
        evidencia = ReconsultaNotaCreditoLocal.create!(reserva_nota_credito_electronica_local: reserva,
          actor: actor, clave: clave, motivo: motivo, estado_fiscal_previo: job.fiscal_status, encf: job.encf)
        job.update!(status: 'unknown', stage: 'reconcile', resolved_at: nil, next_attempt_at: Time.current,
          last_error_code: 'ACCOUNTING_NOTE_REQUERY_REQUESTED', last_error_message: 'Reconsulta solicitada sin retransmisión.')
        evidencia
      end
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def self.reconciliar!(nota_id)
      reserva = ReservaNotaCreditoElectronicaLocal.find_by(nota_id: nota_id)
      return unless reserva&.estado == 'pendiente'
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'nota', action: 'create', record_id: nota_id)
      job = DgiiSendJob.find_by(document_type: 'Nota', document_id: nota_id)
      return unless request && job && job.stage == 'resolved' && job.resolved_at && job.encf.present? && Array(job.track_ids).size <= 1
      aceptada = false
      Nota.transaction do
        Inventario::Ledger.lock!
        reserva.lock!
        request.lock!
        job.lock!
        nota = Nota.lock.find(nota_id)
        next unless reserva.estado == 'pendiente' && job.encf == nota.numero_comprobante && job.status == job.fiscal_status &&
          nota.dgii_fiscal_status == job.fiscal_status
        case job.fiscal_status
        when 'accepted'
          next unless job.sequence_status == 'used' && !nota.estado?
          request.update!(response_payload: request.response_payload.merge('state' => 'accepted_pending_apply',
            'dgii_response' => { 'known' => true, 'accepted' => true, 'status' => HTTP_STATUS_CODE[:ok],
              'data' => { 'estado' => 'Aceptado', 'trackId' => job.track_id }, 'msg' => ['Aceptación fiscal confirmada.'] }))
          aceptada = true
        when 'rejected'
          next if nota.estado? || ContabilizacionAutomatica.exists?(origen_type: 'Nota', origen_id: nota.id, estado: 'procesada')
          reserva.update!(estado: 'rechazado', resuelto_at: Time.current)
          request.update!(response_payload: { state: 'failed', status: HTTP_STATUS_CODE[:conflict], data: nil,
            msg: ['DGII rechazó la nota; no se aplicaron efectos locales.'] })
        end
      end
      return Nota.finalizar_nota_electronica_aceptada!(request: request, idempotency_key: request.idempotency_key) if aceptada

      nil
    end

    def self.reconciliar_pendientes!
      ReservaNotaCreditoElectronicaLocal.where(estado: 'pendiente').find_each do |reserva|
        reconciliar!(reserva.nota_id)
      rescue StandardError => error
        Rails.logger.error({ event: 'nota_credito_local_reconciliacion_pendiente', reserva_id: reserva.id, code: error.class.name }.to_json)
      end
    end
  end
end
