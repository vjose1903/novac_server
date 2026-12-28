module Contabilidad
  # La solicitud y sus aplicaciones reservan el saldo hasta conocer el resultado fiscal.
  class ReservaNotaCreditoVentaFx
    ESTADOS = %w[prepared submitted retrying accepted_pending_apply uncertain].freeze

    def self.habilitada?
      ENV.fetch('NOVAC_NOTAS_ELECTRONICAS_FX_HABILITADAS', 'false') == 'true'
    end

    def self.pendientes(fecha_desde: nil, fecha_hasta: nil)
      solicitudes = Inventario::IdempotencyRequest.where(entity_type: 'nota', action: 'create')
        .where("response_payload->>'state' IN (?)", ESTADOS).select(:record_id)
      facturas_fx = PartidaCuentaCobrarDivisa.where(evento: 'factura').select(:cabecera_factura_id)
      notas_fx = FacturaAplicada.where(cabecera_factura_id: facturas_fx).select(:nota_id)
      scope = Nota.where(id: solicitudes).where(id: notas_fx)
      scope = scope.where('fecha_equivalente >= ?', fecha_desde.to_date.beginning_of_day) if fecha_desde
      scope = scope.where('fecha_equivalente <= ?', fecha_hasta.to_date.end_of_day) if fecha_hasta
      scope
    end

    def self.nota_fx?(nota)
      nota && ![TiposNotasId.debito, TiposNotasId.debito_electronica].compact.map(&:to_i).include?(nota.tipo_factura_id.to_i) &&
        FacturaAplicada.where(nota_id: nota.id, cabecera_factura_id:
        PartidaCuentaCobrarDivisa.where(evento: 'factura').select(:cabecera_factura_id)).exists?
    end

    # Llamar bajo el advisory de las facturas afectadas.
    def self.para_facturas?(ids, excepto_nota_id: nil)
      notas = pendientes
      notas = notas.where.not(id: excepto_nota_id) if excepto_nota_id
      FacturaAplicada.where(cabecera_factura_id: ids, nota_id: notas.select(:id)).exists?
    end

    def self.exigir_sin_reserva!(ids, excepto_nota_id: nil)
      return unless para_facturas?(ids, excepto_nota_id: excepto_nota_id)

      raise Nota::CreationError, 'La factura tiene una nota electrónica FX pendiente de resolución fiscal; no se puede modificar su saldo.'
    end

    # Un resultado fiscal aceptado no equivale a una contabilización local.
    def self.verificar_contabilizacion!(nota)
      posting = ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta', origen_type: 'Nota',
        origen_id: nota.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      partida = PartidaCuentaCobrarDivisa.find_by(origen_type: 'Nota', origen_id: nota.id, evento: 'nota_credito')
      aplicacion = nota.facturas_aplicadas.first
      detalle = aplicacion&.detalles_facturas_notas&.first
      gl = partida&.detalle_asiento_contable
      unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? &&
          partida && aplicacion && detalle && gl && partida.cabecera_factura_id == aplicacion.cabecera_factura_id &&
          partida.cliente_id == nota.cliente_id && partida.origen_detalle_type == 'DetalleFacturaNota' &&
          partida.origen_detalle_id == detalle.id && partida.importe_divisa == detalle.total.to_d.abs &&
          gl.cabeza_asiento_contable_id == asiento.id && gl.rol_contable == 'cuenta_por_cobrar' &&
          gl.tercero_type == 'Cliente' && gl.tercero_id == nota.cliente_id &&
          gl.valor_debito.to_d.zero? && gl.valor_credito.to_d == partida.importe_funcional
        raise Nota::CreationError, 'La nota FX no conserva un asiento y una partida CxC coherentes; no se confirmó su aplicación.'
      end
    end

    # Solo consulta resultados fiscales persistidos. Nunca transmite ni reenvía el documento.
    def self.reconciliar!(nota_id)
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'nota', action: 'create', record_id: nota_id)
      return unless request && ESTADOS.include?(request.response_payload['state'])

      job = DgiiSendJob.find_by(document_type: 'Nota', document_id: nota_id)
      return unless job && job.stage == 'resolved' && %w[accepted accepted_conditional rejected].include?(job.fiscal_status)

      accepted = false
      response = nil
      Nota.transaction do
        Inventario::Ledger.lock!
        request.lock!
        next unless ESTADOS.include?(request.response_payload['state'])

        nota = Nota.lock.find(nota_id)
        next unless nota_fx?(nota)

        job = nota.dgii_send_job
        next unless job && job.document_type == 'Nota' && job.document_id == nota.id &&
          job.encf.present? && job.encf == nota.numero_comprobante &&
          job.stage == 'resolved' && job.status == job.fiscal_status && job.resolved_at.present?
        next if Array(job.track_ids).many?

        case job.fiscal_status
        when 'accepted', 'accepted_conditional'
          next unless nota.dgii_fiscal_status == job.fiscal_status && job.sequence_status == 'used'

          data = { 'estado' => job.fiscal_status == 'accepted' ? 'Aceptado' : 'Aceptado Condicional',
            'trackId' => job.track_id }
          request.update!(response_payload: request.response_payload.merge('state' => 'accepted_pending_apply',
            'dgii_response' => { 'known' => true, 'accepted' => true, 'status' => HTTP_STATUS_CODE[:ok], 'data' => data,
              'msg' => ['DGII aceptó la nota; se aplicará localmente sin reenviar.'] }))
          accepted = true
        when 'rejected'
          next unless nota.dgii_fiscal_status == 'rejected' && !nota.estado? &&
            !ContabilizacionAutomatica.exists?(origen_type: 'Nota', origen_id: nota.id, estado: 'procesada') &&
            !PartidaCuentaCobrarDivisa.exists?(origen_type: 'Nota', origen_id: nota.id)

          response = Response.new
          response.add_msg(job.last_error_message.presence || 'DGII rechazó la nota. No se aplicaron cambios locales.')
          response.set_status(HTTP_STATUS_CODE[:conflict])
          request.update!(response_payload: { state: 'failed', status: response.get_status, data: nil, msg: response.get_msgs })
        end
      end
      return Nota.finalizar_nota_electronica_aceptada!(request: request, idempotency_key: request.idempotency_key) if accepted

      response
    end

    def self.reconciliar_pendientes!
      resueltos = DgiiSendJob.where(document_type: 'Nota', stage: 'resolved',
        fiscal_status: %w[accepted accepted_conditional rejected]).select(:document_id)
      pendientes.where(id: resueltos).select(:id).find_each do |nota|
        reconciliar!(nota.id)
      rescue StandardError => error
        Rails.logger.error({ event: 'nota_fx_fiscal_reconciliation_failed', nota_id: nota.id, code: error.class.name }.to_json)
      end
    end
  end
end
