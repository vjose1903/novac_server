require 'bigdecimal'

class Nota < ApplicationRecord
  class CreationError < StandardError; end

  def self.dgii_creation_context
    Thread.current[:novac_dgii_creation_context] ||= {}
    Thread.current[:novac_dgii_creation_context][name] ||= {}
  end

  belongs_to :cliente, optional: true
  belongs_to :user
  belongs_to :usuario_anulador, class_name: 'User', foreign_key: :anulada_por_id, optional: true
  belongs_to :tipo_factura

  has_many :facturas_aplicadas,      dependent: :destroy
  has_many :detalles_facturas_notas, through: :facturas_aplicadas, dependent: :destroy
  has_many :asignaciones_faltantes_nota_credito, class_name: 'AsignacionFaltanteNotaCredito', dependent: :restrict_with_error
  has_one :dgii_send_job, as: :document, dependent: :restrict_with_error
  has_one :reserva_nota_credito_electronica_local, dependent: :restrict_with_error
  before_update :proteger_reserva_electronica_local
  before_destroy -> { proteger_reserva_electronica_local(true) }

  def proteger_reserva_electronica_local(destruyendo = false)
    return if Thread.current[:novac_aplicando_nota_electronica_local] == id
    return unless ReservaNotaCreditoElectronicaLocal.exists?(nota_id: id)
    campos_fiscales = %w[is_aceptada dgii_message fecha_hora_firma trackId security_code xml_file_name qr_url_dgii razon updated_at]
    return if !destruyendo && !changes_to_save.empty? && (changes_to_save.keys - campos_fiscales).empty?

    errors.add(:base, 'La nota electrónica conserva evidencia histórica y no se puede modificar.')
    throw :abort
  end

  def dgii_print_mode
    if (reserva = reserva_nota_credito_electronica_local) && reserva.estado != 'aplicado'
      return reserva.estado == 'rechazado' ? 'blocked' : 'wait'
    end
    return 'normal' if %w[accepted accepted_conditional].include?(dgii_fiscal_status)
    return 'blocked' if dgii_fiscal_status == 'rejected' || dgii_send_status == 'needs_review'
    return 'contingency' if dgii_contingency
    'wait'
  end

  def dgii_send_job_id
    dgii_send_job&.id
  end

  has_one  :document_reference_as_origin,     :as => :document_origin,     dependent: :destroy, class_name: 'DocumentReference'
  has_one  :document_reference_as_referenced, :as => :document_referenced, dependent: :destroy, class_name: 'DocumentReference'

  validates :user,      presence: { :message => 'Falta el usuario creador de la nota.' }
  validates :total,     presence: { :message => 'El total de la nota no puede estar vacío.' }


  def self.models_includes
    includes = [{user: :documentos_de_identidad}, {cliente: :documentos_de_identidad}, :tipo_factura, {facturas_aplicadas: :cabecera_factura}, {detalles_facturas_notas: [:articulo, :detalle_factura]} ]
    return includes
  end

  def self.create_nota(params)
    res = Response.new
    tipo_nota_id = (params[:tipo_factura_id] || params['tipo_factura_id']).to_s.to_i
    tipos_electronicos = [TiposNotasId.credito_electronica, TiposNotasId.debito_electronica].compact.map(&:to_i)
    is_electronica = (params[:serie] || params['serie']).to_s == SerieFactura.electronica.to_s || tipos_electronicos.include?(tipo_nota_id)
    if system_has_contabilidad == true && is_electronica && tipo_nota_id != TiposNotasId.debito_electronica.to_i &&
        tipo_nota_id == TiposNotasId.debito.to_i
      res.add_msg('La nota de débito electrónica requiere un flujo fiscal aceptado; no se reservó secuencia ni se envió a DGII.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    validar_nota_local = false
    if system_has_contabilidad == true && is_electronica
      aplicaciones = params[:facturas_aplicadas] || params['facturas_aplicadas'] || []
      filas = aplicaciones.is_a?(Array) ? aplicaciones : []
      ids = filas.map do |fila|
        (fila[:cabecera_factura_id] || fila['cabecera_factura_id']).to_s.to_i if fila.respond_to?(:key?)
      end
      credito_fx = tipo_nota_id == TiposNotasId.credito_electronica&.to_i && ids.length == 1 && ids.first.to_s.to_i.positive? &&
        PartidaCuentaCobrarDivisa.exists?(cabecera_factura_id: ids.first, evento: 'factura')
      validar_nota_local = !credito_fx
    end
    begin
      idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :nota)
      fingerprint_payload = Inventario::Idempotency.payload_from(params, wrapper: :nota)
        .merge('actor_id' => get_current_user[:id])
      fingerprint = Inventario::Idempotency.fingerprint(fingerprint_payload)
    rescue Inventario::Idempotency::Error => error
      message = error.message == 'Debe enviar una clave de idempotencia para registrar el movimiento.' ?
        'Debe enviar una clave de idempotencia para crear la nota.' : error.message
      res.add_msg(message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    request = nil
    reservation_created = false
    begin
      Nota.transaction do
        # Commit this reservation before any fiscal mutation or DGII request.
        Inventario::Ledger.lock!
        request = Inventario::Idempotency.find_request!(
          entity_type: 'nota', action: 'create', key: idempotency_key, fingerprint: fingerprint
        )
        unless request
          Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.validar_solicitud!(params) if validar_nota_local
          request = Inventario::Idempotency.store_request!(
            entity_type: 'nota', action: 'create', key: idempotency_key, fingerprint: fingerprint,
            record_id: 0, actor_id: get_current_user[:id],
            response_payload: { state: 'pending', status: HTTP_STATUS_CODE[:conflict], data: nil, msg: [] }
          )
          reservation_created = true
        end
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict, Inventario::Ledger::Error,
           Contabilidad::ReconocimientoNotaCreditoElectronicaLocal::Error,
           ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    return replay_nota_request(request, params, idempotency_key, is_electronica: is_electronica) unless reservation_created

    if is_electronica
      return create_nota_electronica_durable(params, request: request, idempotency_key: idempotency_key)
    end

    begin
      Nota.transaction do
        Inventario::Ledger.lock!
        lock_invoice_rows_and_validate_returns!(params)
        res = create_nota_transaction(params, idempotency_key: idempotency_key)

        if res.status_valid
          response_data = res.get_data
          record_id = response_data.respond_to?(:[]) ? (response_data[:id] || response_data['id']) : nil
          raise CreationError, 'No se pudo identificar la nota creada para guardar su resultado idempotente.' if record_id.blank?

          persist_nota_request_result!(
            request: request,
            state: 'succeeded',
            response: res,
            record_id: record_id
          )
        else
          raise ActiveRecord::Rollback
        end
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict, Inventario::Ledger::Error,
           CreationError, Inventario::AsignadorFaltantesNotaCredito::Error,
           ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound,
           Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
           Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
           Contabilidad::AsientosAutomaticos::ErrorPersistencia => error
      res.add_msg(error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue StandardError => error
      Rails.logger.error("Fallo al crear nota local: #{error.message}")
      res.add_msg('No se pudo crear la nota.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    unless res.status_valid
      begin
        finalize_nota_request!(
          request: request,
          state: 'failed',
          response: res,
          record_id: 0
        )
      rescue StandardError => receipt_error
        Rails.logger.error("No se pudo finalizar el recibo idempotente de nota: #{receipt_error.message}")
        res.add_msg('No se pudo guardar el resultado idempotente. No reenvíe la nota hasta confirmar el resultado con soporte.')
      end
    end

    res
  end

  def self.create_nota_electronica_durable(params, request:, idempotency_key:)
    unless dgii_microservice_enabled?
      response = Response.new
      response.add_msg('No se puede registrar una nota electrónica sin confirmar su aceptación con DGII.')
      response.set_status(HTTP_STATUS_CODE[:conflict])
      finalize_nota_request!(request: request, state: 'failed', response: response, record_id: 0)
      return response
    end

    begin
      nota = prepare_nota_electronica!(params, request: request)
    rescue StandardError => error
      response = Response.new
      response.add_msg(error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message)
      response.set_status(HTTP_STATUS_CODE[:conflict])
      finalize_nota_request!(request: request, state: 'failed', response: response, record_id: 0)
      return response
    end

    if (job = nota.dgii_send_job)
      if job.status == 'sending' && job.stage == 'direct_preparing'
        DgiiSendWorker.process_direct_initial_job!(job.id)
      end
      if Contabilidad::ReservaNotaCreditoVentaFx.nota_fx?(nota)
        reconciled = Contabilidad::ReservaNotaCreditoVentaFx.reconciliar!(nota.id)
        return reconciled if reconciled

        return respuesta_nota_fx_pendiente(nota)
      end
      if Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.nota_local?(nota)
        result = Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota.id)
        return result if result
        return replay_nota_request(request.reload, {}, idempotency_key, is_electronica: true) if request.reload.response_payload['state'] == 'failed'

        return respuesta_nota_fx_pendiente(nota)
      end
      nota.reload
      job.reload
      response = Response.new
      response.set_data(nota, { all: true, dgii_send_job_id: true, dgii_print_mode: true })
      response.add_msg(
        if nota.dgii_print_mode == 'contingency'
          'La nota quedó en cola y se imprimirá en contingencia.'
        elsif nota.dgii_send_status == 'accepted' || nota.dgii_send_status == 'accepted_conditional'
          'Nota aceptada por DGII.'
        elsif nota.dgii_send_status == 'rejected'
          'La nota fue rechazada por DGII.'
        else
          'Nota creada y encolada para envío a DGII.'
        end
      )
      persist_nota_request_result!(request: request, state: 'succeeded', response: response, record_id: nota.id)
      return response
    end

    enviar_nota_electronica_durable!(nota, request: request, idempotency_key: idempotency_key)
  end

  def self.prepare_nota_electronica!(params, request:)
    nota = nil
    Nota.transaction do
      Inventario::Ledger.lock!
      request.lock!
      request_state = request.response_payload['state']
      if request_state == 'prepared' && request.record_id.to_i.positive?
        nota = Nota.find(request.record_id)
        next
      end
      raise CreationError, 'La solicitud ya avanzó a un estado fiscal que no admite preparación.' unless request_state == 'pending' && request.record_id.to_i.zero?

      tipo_de_factura = TipoFactura.find_by_id(params[:tipo_factura_id] || params['tipo_factura_id'])
      raise CreationError, 'No se encontró el tipo de nota indicado.' unless tipo_de_factura

      lock_invoice_rows_and_validate_returns!(params)
      factura_ids = (params[:facturas_aplicadas] || params['facturas_aplicadas']).map do |aplicacion|
        (aplicacion[:cabecera_factura_id] || aplicacion['cabecera_factura_id']).to_i
      end
      ventas_fx = CabeceraFactura.where(id: factura_ids, tipo: 'venta').joins(:divisa).where(divisas: { is_principal: false }).exists? ||
        PartidaCuentaCobrarDivisa.exists?(cabecera_factura_id: factura_ids)
      if ventas_fx
        habilitada_fx = tipo_de_factura.id.to_i == TiposNotasId.debito_electronica.to_i ?
          Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.debito_fx_habilitado? : Contabilidad::ReservaNotaCreditoVentaFx.habilitada?
        unless habilitada_fx && system_has_contabilidad == true
          raise CreationError, 'Las notas electrónicas FX no están habilitadas; no se reservó secuencia ni se envió a DGII.'
        end
        debito_fx = tipo_de_factura.id.to_i == TiposNotasId.debito_electronica.to_i
        unless (tipo_de_factura.id.to_i == TiposNotasId.credito_electronica.to_i || debito_fx) && factura_ids.uniq.one? &&
            PartidaCuentaCobrarDivisa.exists?(cabecera_factura_id: factura_ids.first, evento: 'factura')
          raise CreationError, 'La nota electrónica FX requiere una sola venta a crédito con auxiliar histórico verificable.'
        end
      end
      check = Nota.check_facturas(params, is_electronica: true)
      raise CreationError, check.get_msgs.to_a.join(' ') unless check.status_valid

      sequence_response = Nota.find_secuencias(params, tipo_de_factura: tipo_de_factura, is_electronica: true)
      raise CreationError, sequence_response.get_msgs.to_a.join(' ') unless sequence_response.status_valid
      sequences = sequence_response.get_data
      paquete_comprobante = sequences[:actual_paquete_comprobante]
      raise CreationError, 'No se puede reservar de forma segura la secuencia electrónica de esta nota.' unless paquete_comprobante && paquete_comprobante[:is_paquete]
      if Nota.where(numero_documento: sequences[:numero_documento], tipo_factura_id: tipo_de_factura.id).exists?
        raise CreationError, 'El número de nota ya existe.'
      end

      data_facturas = check.get_data
      nota = Nota.new(
        cliente_id: params[:cliente_id] || params['cliente_id'],
        user_id: get_current_user[:id],
        tipo_factura_id: tipo_de_factura.id,
        bruto: params[:bruto] || params['bruto'],
        itbis: params[:itbis] || params['itbis'],
        total: params[:total] || params['total'],
        numero_documento: sequences[:numero_documento],
        numero_comprobante: sequences[:numero_comprobante],
        fecha_equivalente: fecha_documento_nota(params),
        fecha_valida: params[:fecha_valida] || params['fecha_valida'],
        serie: params[:serie] || params['serie'] || SerieFactura.electronica,
        estado: false,
        no_cliente_nombre: data_facturas[:no_cliente_nombre],
        no_cliente_direccion: data_facturas[:no_cliente_direccion],
        no_cliente_rnc: data_facturas[:no_cliente_rnc]
      )

      dependencies = [{ modelo: FacturaAplicada, key_object: 'facturas_aplicadas', padre: nota }]
      dependency_response = crear_actualizar_dependencias(dependencies, params) do |key, values|
        nota.facturas_aplicadas = values if key == 'facturas_aplicadas'
      end
      raise CreationError, dependency_response.get_msgs.to_a.join(' ') unless dependency_response.status_valid
      raise CreationError, nota.errors.full_messages.to_sentence unless nota.errors.empty?
      raise CreationError, nota.errors.full_messages.to_sentence unless nota.save

      nota.identificador = Nota.makeIdentificador(nota)
      raise CreationError, nota.errors.full_messages.to_sentence unless nota.save

      detail_response = persist_nota_details!(nota)
      raise CreationError, detail_response.get_msgs.to_a.join(' ') unless detail_response.status_valid

      # Reserve both sequences before the external request so a concurrent note
      # cannot reuse this e-NCF while the DGII call is in flight.
      sequence_update = Nota.update_secuencias(sequences, increment_secuencia_comprobante: true)
      raise CreationError, sequence_update.get_msgs.to_a.join(' ') unless sequence_update.status_valid

      request.lock!
      request.update!(
        record_id: nota.id,
        response_payload: { state: 'prepared', status: HTTP_STATUS_CODE[:conflict], data: nil, msg: [] }
      )
      allocation_response = persistir_asignaciones_despachos!(nota, params)
      raise CreationError, allocation_response.get_msgs.to_a.join(' ') unless allocation_response.status_valid
      Contabilidad::AsientosAutomaticos::NotaCreditoVenta.new.validar!(nota: nota, preflight: true)
      if ventas_fx
        factura = CabeceraFactura.find(factura_ids.first)
        serie_valida = factura.serie != SerieFactura.electronica ||
          (tipo_de_factura.id.to_i == TiposNotasId.debito_electronica.to_i && factura.dgii_fiscal_status == 'accepted')
        unless serie_valida && !factura.is_external? &&
            factura.condicion.to_s.casecmp('crédito').zero? && !factura.is_adelantada?
          raise CreationError, 'La nota electrónica FX solo admite una factura normal local a crédito.'
        end
        PeriodoFiscal.with_open_period_for!(nota.fecha_equivalente.to_date)
        Contabilidad::Fiscal::NotaVentaFx.new.validar!(nota)
      end
      DgiiWorkerControl.reserve_creation_job!(nota, DGII_MANAGER.snapshot(nota))
      if system_has_contabilidad == true && (!ventas_fx || tipo_de_factura.id.to_i == TiposNotasId.debito_electronica.to_i)
        job = DgiiSendJob.find_by!(document_type: 'Nota', document_id: nota.id)
        Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reservar!(nota, job)
      end
    end
    nota
  end

  def self.enviar_nota_electronica_durable!(nota, request:, idempotency_key:)
    can_submit = false
    attempt = nil
    request.with_lock do
      payload = request.response_payload
      request_state = payload['state']
      can_submit = request_state == 'prepared' ||
        (request_state == 'retrying' && payload['retry_sequence_reserved'] == true)
      if can_submit
        attempt = payload['dgii_attempt'].to_i + 1
        request.update!(response_payload: payload.merge(
          'state' => 'submitted', 'dgii_response' => nil,
          'retry_sequence_reserved' => false, 'dgii_attempt' => attempt
        ))
      end
    end
    return replay_nota_request(request, {}, idempotency_key, is_electronica: true) unless can_submit

    response_dgii = DGII_MANAGER.send(nota) do |document, _raw_response, data_response, result|
      persist_dgii_response_receipt!(request, document, data_response, result, attempt: attempt)
    end
    data_dgii = response_dgii.get_data || {}

    if !response_dgii.status_valid && data_dgii[:secuenciaUtilizada] == true &&
       request.reload.response_payload['sequence_retries'].to_i < 5
      unless claim_dgii_sequence_retry!(request, attempt: attempt)
        return replay_nota_request(request, {}, idempotency_key, is_electronica: true)
      end

      unless reasignar_secuencia_dgii_durable!(nota, request: request)
        current_state = request.reload.response_payload['state']
        return replay_nota_request(request, {}, idempotency_key, is_electronica: true) unless current_state == 'retrying'
        return respuesta_conflicto('No se pudo reservar la siguiente secuencia fiscal; la nota queda bloqueada para revisión.')
      end

      return enviar_nota_electronica_durable!(nota.reload, request: request, idempotency_key: idempotency_key)
    end

    if response_dgii.status_valid
      accepted_receipt = false
      request.with_lock do
        payload = request.response_payload
        if payload['state'] == 'submitted' && payload['dgii_attempt'].to_i == attempt
          request.update!(response_payload: payload.merge(
            'state' => 'accepted_pending_apply', 'status' => response_dgii.get_status,
            'data' => data_dgii, 'msg' => response_dgii.get_msgs,
            'dgii_response' => {
              known: true, accepted: true, status: response_dgii.get_status,
              data: data_dgii, msg: response_dgii.get_msgs
            }
          ))
          accepted_receipt = true
        elsif %w[accepted_pending_apply succeeded].include?(payload['state'])
          accepted_receipt = true
        end
      end
      return replay_nota_request(request, {}, idempotency_key, is_electronica: true) if accepted_receipt
      return replay_nota_request(request, {}, idempotency_key, is_electronica: true)
    end

    definitive = data_dgii[:estado].present? || data_dgii[:secuenciaUtilizada] == true
    state = definitive ? 'failed' : 'uncertain'
    response_recorded = false
    request.with_lock do
      payload = request.response_payload
      if payload['state'] == 'submitted' && payload['dgii_attempt'].to_i == attempt
        nota.reload
        persistir_respuesta_dgii_en_nota!(
          nota, data_dgii, messages: response_dgii.get_msgs,
          default_status: definitive ? 'Rechazado' : 'Pendiente de confirmación', active: false
        )
        request.update!(response_payload: payload.merge(
          'state' => state, 'status' => response_dgii.get_status, 'data' => data_dgii,
          'msg' => definitive ? response_dgii.get_msgs : ['El resultado de DGII es incierto; la nota queda bloqueada y no se reenviará.']
        ))
        response_recorded = true
      end
    end
    return replay_nota_request(request, {}, idempotency_key, is_electronica: true) unless response_recorded

    replay_nota_request(request, {}, idempotency_key, is_electronica: true)
  rescue StandardError => error
    Rails.logger.error("Fallo en envío durable de nota #{nota&.id}: #{error.message}")
    reconciled_response = reconciliar_submission_receipt!(request: request, idempotency_key: idempotency_key)
    return reconciled_response if reconciled_response
    durable_payload = request.reload.response_payload
    durable_dgii = durable_payload['dgii_response'] || {}
    durable_data = durable_dgii['data'] || {}
    if durable_dgii['known'] && durable_dgii['accepted'] == false && durable_data['secuenciaUtilizada'] == true &&
       durable_payload['sequence_retries'].to_i < 5
      return replay_nota_request(request, {}, idempotency_key, is_electronica: true)
    end

    response = Response.new
    response.add_msg('No se pudo confirmar el resultado de DGII. La nota queda bloqueada para evitar un envío duplicado; revise el estado antes de reintentar.')
    response.set_status(HTTP_STATUS_CODE[:conflict])
    owns_submission = false
    request.with_lock do
      payload = request.response_payload
      owns_submission = payload['state'] == 'submitted' && payload['dgii_attempt'].to_i == attempt.to_i
      request.update!(response_payload: payload.merge('state' => 'uncertain')) if owns_submission
    end
    return replay_nota_request(request, {}, idempotency_key, is_electronica: true) unless owns_submission

    response
  end

  def self.persist_dgii_response_receipt!(request, nota, data_response, result, attempt:)
    persisted = false
    request.with_lock do
      payload = request.response_payload
      next unless payload['state'] == 'submitted' && payload['dgii_attempt'].to_i == attempt

      nota.save!
      request.update!(response_payload: payload.merge(
        'dgii_response' => {
          'known' => true,
          'accepted' => result.status_valid,
          'status' => result.get_status,
          'data' => data_response,
          'msg' => result.get_msgs
        }
      ))
      persisted = true
    end
    persisted
  end

  def self.claim_dgii_sequence_retry!(request, attempt:)
    claimed = false
    request.with_lock do
      payload = request.response_payload
      dgii = payload['dgii_response'] || {}
      data = dgii['data'] || {}
      if payload['state'] == 'submitted' && payload['dgii_attempt'].to_i == attempt &&
         payload['sequence_retries'].to_i < 5 && dgii['known'] && dgii['accepted'] == false && data['secuenciaUtilizada'] == true
        request.update!(response_payload: payload.merge(
          'state' => 'retrying', 'sequence_retries' => payload['sequence_retries'].to_i + 1
        ))
        claimed = true
      end
    end
    claimed
  rescue StandardError => error
    Rails.logger.error("No se pudo reservar el reintento de secuencia DGII para request #{request.id}: #{error.message}")
    false
  end

  def self.persistir_respuesta_dgii_en_nota!(nota, data, messages:, default_status:, active:)
    response_data = data || {}
    read_value = lambda do |key|
      response_data[key.to_s].presence || response_data[key.to_sym].presence
    end
    nota.is_aceptada = read_value.call(:estado) || default_status
    nota.dgii_message = Array(messages).join(' ').presence || nota.dgii_message
    nota.fecha_hora_firma = read_value.call(:fecha_hora_firma) if read_value.call(:fecha_hora_firma)
    nota.trackId = read_value.call(:trackId) if read_value.call(:trackId)
    nota.security_code = read_value.call(:security_code) if read_value.call(:security_code)
    nota.xml_file_name = read_value.call(:xml_file_name) if read_value.call(:xml_file_name)
    nota.qr_url_dgii = read_value.call(:qr_url_dgii) if read_value.call(:qr_url_dgii)
    nota.razon = read_value.call(:razon) if read_value.call(:razon)
    nota.estado = active
    nota.save!
  end

  def self.reasignar_secuencia_dgii_durable!(nota, request:)
    success = false
    Nota.transaction do
      Inventario::Ledger.lock!
      request.lock!
      request_payload = request.response_payload
      unless request_payload['state'] == 'retrying'
        next
      end
      if request_payload['retry_sequence_reserved'] == true
        success = true
        next
      end

      paquete_response = SecuenciaComprobante.get_paquete_rnc_by_estado(nota.tipo_factura_id, true)
      raise CreationError, paquete_response.get_msgs.to_a.join(' ') unless paquete_response.status_valid
      paquete = paquete_response.get_data
      next_secuencia = paquete.secuencia.to_i
      comprobante = nota.numero_comprobante.to_s
      nota.numero_comprobante = comprobante.sub(/\d{10}\z/, format('%010d', next_secuencia))
      raise CreationError, nota.errors.full_messages.to_sentence unless nota.save

      reserve_response = SecuenciaComprobante.aumentar_secuencia_comprobante(paquete.id) if paquete.is_paquete
      raise CreationError, reserve_response.get_msgs.to_a.join(' ') if reserve_response && !reserve_response.status_valid
      request.update!(response_payload: request_payload.merge(
        'retry_sequence_reserved' => true,
        'retry_numero_comprobante' => nota.numero_comprobante
      ))
      success = true
    end
    success
  rescue StandardError => error
    Rails.logger.error("No se pudo reservar una nueva secuencia DGII para nota #{nota.id}: #{error.message}")
    false
  end

  def self.reconciliar_submission_receipt!(request:, idempotency_key:)
    result = nil
    request.with_lock do
      next unless request.response_payload['state'] == 'submitted' && request.record_id.to_i.positive?

      nota = Nota.find_by(id: request.record_id)
      next unless nota

      acceptance = nota.is_aceptada.to_s.downcase
      fiscal_response = request.response_payload['dgii_response'] || {}
      fiscal_data = fiscal_response['data'] || {}
      accepted = fiscal_response['known'] && fiscal_response['accepted'] == true
      rejected = fiscal_response['known'] && (
        fiscal_data['estado'].to_s.downcase == 'rechazado' || fiscal_data['secuenciaUtilizada'] == true
      )
      if accepted || acceptance == 'aceptado'
        request.update!(response_payload: {
          state: 'accepted_pending_apply', status: fiscal_response['status'] || HTTP_STATUS_CODE[:ok],
          data: fiscal_data, dgii_response: fiscal_response,
          msg: fiscal_response['msg'] || ['DGII aceptó la nota; se reanudará la aplicación local sin reenviar.']
        })
        result = :accepted
      elsif rejected
        persistir_respuesta_dgii_en_nota!(
          nota, fiscal_data, messages: fiscal_response['msg'], default_status: 'Rechazado', active: false
        )
        response = Response.new
        response.add_msg(Array(fiscal_response['msg']).join(' ').presence || nota.dgii_message.presence || 'DGII rechazó la nota. No se aplicaron balances ni movimientos de inventario.')
        response.set_status(HTTP_STATUS_CODE[:conflict])
        request.update!(response_payload: {
          state: 'failed', status: response.get_status, data: fiscal_data, msg: response.get_msgs
        })
        result = response
      elsif fiscal_response['known']
        persistir_respuesta_dgii_en_nota!(
          nota, fiscal_data, messages: fiscal_response['msg'],
          default_status: 'Pendiente de confirmación', active: false
        )
        request.update!(response_payload: request.response_payload.merge('state' => 'uncertain'))
        result = nil
      else
        response = Response.new
        response.add_msg('No hay evidencia fiscal durable para confirmar el resultado. La nota queda bloqueada y no se reenviará.')
        response.set_status(HTTP_STATUS_CODE[:conflict])
        result = response
      end
    end

    return finalizar_nota_electronica_aceptada!(request: request, idempotency_key: idempotency_key) if result == :accepted
    result
  rescue StandardError => error
    Rails.logger.error("No se pudo reconciliar receipt DGII para nota #{request.record_id}: #{error.message}")
    nil
  end

  def self.finalizar_nota_electronica_aceptada!(request:, idempotency_key:)
    response = Response.new
    contexto_fx = false
    contexto_local = false
    anterior_nota = nil
    usuario_anterior = nil
    contabilidad_anterior = nil
    Nota.transaction do
      Inventario::Ledger.lock!
      reserva_local = ReservaNotaCreditoElectronicaLocal.lock.find_by(nota_id: request.record_id)
      request.lock!
      if request.response_payload['state'] == 'succeeded'
        payload = request.response_payload
        response = Response.new(nil, payload['status'] || HTTP_STATUS_CODE[:ok], payload['data'], payload['msg'] || [])
        next
      end
      raise CreationError, 'La nota no tiene un resultado aceptado pendiente de aplicar.' unless request.response_payload['state'] == 'accepted_pending_apply'

      job_local = DgiiSendJob.lock.find_by(document_type: 'Nota', document_id: request.record_id) if reserva_local
      nota = Nota.lock.find(request.record_id)
      Contabilidad::AdvisoryLock.acquire_cxc_fx_facturas!(nota.facturas_aplicadas.pluck(:cabecera_factura_id))
      if Contabilidad::ReservaNotaCreditoVentaFx.nota_fx?(nota)
        Contabilidad::ReservaNotaCreditoVentaFx.exigir_sin_reserva!(
          nota.facturas_aplicadas.pluck(:cabecera_factura_id), excepto_nota_id: nota.id
        )
        # El worker no tiene el contexto de una petición HTTP. La configuración se
        # lee bajo el mismo lock que utiliza su sincronización con Firebase.
        habilitada = ConfiguracionSistema.with_firebase_sync_lock { ConfiguracionSistema.current&.has_contabilidad }
        actor = User.find_by(id: request.actor_id)
        unless habilitada == true && actor && actor.id == nota.user_id
          raise CreationError, 'No se puede aplicar la nota FX sin contabilidad activa y un autor verificable.'
        end
        usuario_anterior = Thread.current[:current_user]
        contabilidad_anterior = Thread.current[:has_contabilidad]
        contexto_fx = true
        Thread.current[:current_user] = actor
        Thread.current[:has_contabilidad] = habilitada
      end
      if (reserva = reserva_local&.lock!)
        anterior_nota = Thread.current[:novac_aplicando_nota_electronica_local]
        usuario_anterior = Thread.current[:current_user] unless contexto_fx
        contabilidad_anterior = Thread.current[:has_contabilidad] unless contexto_fx
        contexto_local = true
        actor = User.find_by(id: request.actor_id, estado: true)
        unless actor && actor.id == nota.user_id && ConfiguracionSistema.with_firebase_sync_lock { ConfiguracionSistema.current&.has_contabilidad } == true
          raise CreationError, 'La nota requiere contabilidad y autor activos para aplicarse.'
        end
        job = job_local
        unless job && job.stage == 'resolved' && job.fiscal_status == 'accepted' && job.sequence_status == 'used' &&
            job.encf == nota.numero_comprobante && nota.dgii_fiscal_status == 'accepted'
          raise CreationError, 'No hay aceptación fiscal definitiva verificable.'
        end
        Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.validar_aplicacion!(reserva, nota, job)
        Thread.current[:current_user] = actor
        Thread.current[:has_contabilidad] = true
        Thread.current[:novac_aplicando_nota_electronica_local] = nota.id
      end
      dgii_response = request.response_payload['dgii_response'] || {}
      dgii_data = dgii_response['data'] || {}
      validar_nota_credito_sin_faltantes!(nota)
      persistir_respuesta_dgii_en_nota!(
        nota, dgii_data, messages: dgii_response['msg'], default_status: 'Aceptado', active: true
      )
      applied = apply_nota_balances_and_stock!(nota, {}, idempotency_key)
      raise CreationError, applied.get_msgs.to_a.join(' ') unless applied.status_valid

      Contabilidad::AsientosAutomaticos::NotaCreditoVenta.new.procesar!(nota: nota, usuario_creador_id: nota.user_id)
      Contabilidad::AsientosAutomaticos::NotaDebitoVenta.new.procesar!(nota: nota, usuario_creador_id: nota.user_id) if contexto_local
      Contabilidad::ReservaNotaCreditoVentaFx.verificar_contabilizacion!(nota) if contexto_fx
      Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.verificar_contabilizacion!(nota) if contexto_local
      reserva.update!(estado: 'aplicado', resuelto_at: Time.current) if contexto_local

      estado_response = aplicar_estado_facturas_credito_confirmado!(nota)
      raise CreationError, estado_response.get_msgs.to_a.join(' ') unless estado_response.status_valid

      response.set_data(nota, { all: true })
      response.add_msg("#{nota.tipo_factura.descripcion} creada correctamente.")
      request.update!(response_payload: {
        state: 'succeeded', status: response.get_status, data: response.get_data, msg: response.get_msgs
      })
    end
    response
  rescue StandardError => error
    response.add_msg(error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message)
    response.add_msg('DGII aceptó la nota, pero sus cambios locales siguen pendientes y no se confirmaron. Reintente con la misma clave de idempotencia después de corregir la causa; no cree otra nota con una clave distinta.')
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  ensure
    if contexto_fx || contexto_local
      Thread.current[:current_user] = usuario_anterior
      Thread.current[:has_contabilidad] = contabilidad_anterior
    end
    Thread.current[:novac_aplicando_nota_electronica_local] = anterior_nota if contexto_local
  end

  def self.create_nota_transaction(params, idempotency_key:)
    tipo_de_factura = TipoFactura.find_by_id(params[:tipo_factura_id] || params['tipo_factura_id'])
    return respuesta_conflicto('No se encontró el tipo de nota indicado.') unless tipo_de_factura

    check = Nota.check_facturas(params, is_electronica: false)
    return check unless check.status_valid

    sequences_response = Nota.find_secuencias(params, tipo_de_factura: tipo_de_factura, is_electronica: false)
    return sequences_response unless sequences_response.status_valid
    sequences = sequences_response.get_data
    if Nota.where(numero_documento: sequences[:numero_documento], tipo_factura_id: tipo_de_factura.id).exists?
      return respuesta_conflicto('El número de nota ya existe.')
    end

    data_facturas = check.get_data
    nota = Nota.new(
      cliente_id: params[:cliente_id] || params['cliente_id'],
      user_id: get_current_user[:id],
      tipo_factura_id: tipo_de_factura.id,
      bruto: params[:bruto] || params['bruto'],
      itbis: params[:itbis] || params['itbis'],
      total: params[:total] || params['total'],
      numero_documento: sequences[:numero_documento],
      numero_comprobante: sequences[:numero_comprobante],
      fecha_equivalente: fecha_documento_nota(params),
      fecha_valida: params[:fecha_valida] || params['fecha_valida'],
      serie: params[:serie] || params['serie'],
      estado: true,
      no_cliente_nombre: data_facturas[:no_cliente_nombre],
      no_cliente_direccion: data_facturas[:no_cliente_direccion],
      no_cliente_rnc: data_facturas[:no_cliente_rnc]
    )

    dependencies = [{ modelo: FacturaAplicada, key_object: 'facturas_aplicadas', padre: nota }]
    dependency_response = crear_actualizar_dependencias(dependencies, params) do |key, values|
      nota.facturas_aplicadas = values if key == 'facturas_aplicadas'
    end
    return dependency_response unless dependency_response.status_valid
    return respuesta_conflicto(nota.errors.full_messages.to_sentence) unless nota.errors.empty?
    return respuesta_conflicto(nota.errors.full_messages.to_sentence) unless nota.save

    nota.identificador = Nota.makeIdentificador(nota)
    return respuesta_conflicto(nota.errors.full_messages.to_sentence) unless nota.save

    details_response = persist_nota_details!(nota)
    return details_response unless details_response.status_valid

    allocation_response = persistir_asignaciones_despachos!(nota, params)
    return allocation_response unless allocation_response.status_valid

    payload_faltantes = normalizar_payload_asignaciones_faltantes!(params)
    asignaciones_faltantes = Inventario::AsignadorFaltantesNotaCredito.new.prevalidar_nota!(nota: nota,
      payload_por_detalle: payload_faltantes)
    Contabilidad::AsientosAutomaticos::NotaCreditoVenta.new.validar!(nota: nota, preflight: true,
      asignaciones_faltantes: asignaciones_faltantes)
    Contabilidad::AsientosAutomaticos::NotaDebitoVenta.new.validar!(nota: nota)

    response = apply_nota_balances_and_stock!(nota, params, idempotency_key,
      asignaciones_faltantes: asignaciones_faltantes, payload_faltantes: payload_faltantes)
    return response unless response.status_valid

    Contabilidad::AsientosAutomaticos::NotaCreditoVenta.new.procesar!(nota: nota, usuario_creador_id: nota.user_id)
    Contabilidad::AsientosAutomaticos::NotaDebitoVenta.new.procesar!(nota: nota, usuario_creador_id: nota.user_id)

    sequence_response = Nota.update_secuencias(sequences, increment_secuencia_comprobante: true)
    return sequence_response unless sequence_response.status_valid

    response.set_data(nota, { all: true })
    response.add_msg("#{nota.tipo_factura.descripcion} creada correctamente.")
    response
  end

  # Las notas de compra conservan su fecha; las de venta respetan la caja operativa.
  def self.fecha_documento_nota(params)
    aplicaciones = params[:facturas_aplicadas] || params['facturas_aplicadas'] || []
    ids = aplicaciones.map { |fila| fila[:cabecera_factura_id] || fila['cabecera_factura_id'] }
    compra = CabeceraFactura.where(id: ids).where('LOWER(tipo) = ?', TiposFacturasDescripcion.compra.to_s.downcase).exists?
    fecha = params[:fecha_equivalente] || params['fecha_equivalente']
    compra ? (FechaOperativa.en_zona(fecha) || Time.zone.now) : CajaOperativa.fecha_documento(fecha)
  end

  def self.respuesta_conflicto(message)
    response = Response.new
    response.add_msg(message)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  def self.lock_invoice_rows_and_validate_returns!(params)
    raise CreationError, 'No se puede editar una nota existente desde el endpoint de creación.' if params[:id].present?
    applications = params[:facturas_aplicadas] || params['facturas_aplicadas']
    raise CreationError, 'Debe especificar las facturas a aplicar.' unless applications.is_a?(Array) && applications.any?
    raise CreationError, 'La nota debe registrar aplicaciones nuevas, sin identificadores existentes.' if applications.any? { |row| row[:id].present? || row['id'].present? }
    validar_totales_aplicaciones!(params[:total] || params['total'], applications)

    invoice_ids = applications.map { |row| (row[:cabecera_factura_id] || row['cabecera_factura_id']).to_i }.uniq.sort
    Contabilidad::AdvisoryLock.acquire_cxc_fx_facturas!(invoice_ids)
    Contabilidad::ReservaNotaCreditoVentaFx.exigir_sin_reserva!(invoice_ids)
    if Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.para_facturas?(invoice_ids)
      raise CreationError, 'Una factura tiene una nota electrónica local pendiente de resolución fiscal.'
    end
    invoices = CabeceraFactura.where(id: invoice_ids).order(:id).lock.to_a
    if Contabilidad::ReemplazoFiscalElectronico.pendiente?(invoice_ids) ||
        ReemplazoFiscalElectronico.where(factura_fiscal_id: invoice_ids).exists?
      raise CreationError, 'Una factura tiene un reemplazo fiscal pendiente o es un espejo fiscal sin saldo propio.'
    end
    raise CreationError, 'Una o más facturas seleccionadas ya no existen.' unless invoices.map(&:id) == invoice_ids
    if invoices.any? { |factura| RetencionAplicadaContable.activas.exists?(cabecera_factura_id: factura.id) ||
        AjusteCobroContable.activas.exists?(cabecera_factura_id: factura.id) ||
        AplicacionAnticipoContable.where(cabecera_factura_id: factura.id)
          .where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id)).exists? }
      raise CreationError, 'Una factura tiene anticipos, retenciones o descuentos aplicados; reviértalos antes de registrar la nota.'
    end
    if AsignacionRegularizacionFaltante.activas_para_facturas?(invoice_ids)
      raise CreationError, 'Una compra seleccionada tiene faltantes regularizados pendientes de reversa física, WAC y contable; no se puede aplicar una nota de crédito hasta completar esa reversa.'
    end

    source_lines = applications.flat_map do |application|
      lines = application[:detalles_facturas_notas] || application['detalles_facturas_notas'] || []
      raise CreationError, 'Cada aplicación debe enviar una lista de detalles válida.' unless lines.is_a?(Array)
      raise CreationError, 'La nota debe registrar detalles nuevos, sin identificadores existentes.' if lines.any? { |line| line[:id].present? || line['id'].present? }

      invoice_id = (application[:cabecera_factura_id] || application['cabecera_factura_id']).to_i
      lines.map do |line|
        [invoice_id, (line[:detalle_factura_id] || line['detalle_factura_id']).to_i, line]
      end
    end
    source_detail_ids = source_lines.map { |(_, detail_id, _)| detail_id }.uniq.sort
    raise CreationError, 'Debe incluir los detalles de las facturas aplicadas.' if source_detail_ids.empty?
    invoice_details = DetalleFactura.where(id: source_detail_ids).order(:id).lock.to_a
    details_by_id = invoice_details.index_by(&:id)
    source_lines.each do |invoice_id, detail_id, line|
      source_detail = details_by_id[detail_id]
      article_id = (line[:articulo_id] || line['articulo_id']).to_i
      unless source_detail && source_detail.cabecera_factura_id == invoice_id && source_detail.articulo_id == article_id
        raise CreationError, 'Cada devolución debe corresponder al mismo artículo y detalle de la factura aplicada.'
      end
    end

    tipo_factura_id = params[:tipo_factura_id] || params['tipo_factura_id']
    credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].include?(tipo_factura_id.to_s.to_i)
    return true unless credito
    facturas_venta = invoices.select { |factura| factura.tipo.to_s.downcase == 'venta' }
    if FaltanteInventarioValorizado.facturas_venta_con_faltantes?(facturas_venta.map(&:id))
      tipo_normal = tipo_factura_id.to_s.to_i == TiposNotasId.credito.to_i
      unless tipo_normal && Inventario::AsignadorFaltantesNotaCredito.operativa?
        raise CreationError, FaltanteInventarioValorizado::NOTA_CREDITO_BLOQUEADA_MESSAGE
      end
    end

    tipo_factura_id = params[:tipo_factura_id] || params['tipo_factura_id']
    validar_creditos_acumulados!(applications, invoices) if [TiposNotasId.credito, TiposNotasId.credito_electronica].include?(tipo_factura_id.to_s.to_i)

    # The ledger lock serializes note creation; these rows are also locked in
    # ascending ID order so existing active returns cannot race the ceiling check.
    existing_returns = DetalleFacturaNota.joins(factura_aplicada: :nota)
      .where(
        detalle_factura_id: source_detail_ids,
        notas: { tipo_factura_id: [TiposNotasId.credito, TiposNotasId.credito_electronica].compact }
      )
      .where('(notas.estado = TRUE OR notas.id IN (?))', pending_credit_note_ids)
      .order('detalles_facturas_notas.id ASC').lock('FOR UPDATE OF detalles_facturas_notas').to_a
    returned_by_source = existing_returns.each_with_object(Hash.new { |hash, key| hash[key] = BigDecimal('0') }) do |detail, totals|
      raise CreationError, 'Una devolución anterior no conserva su cantidad en unidad base; se requiere revisión antes de agregar otra.' if detail.cantidad_en_unidades.blank?

      totals[detail.detalle_factura_id] += BigDecimal(detail.cantidad_en_unidades.to_s)
    end
    pending_by_source = Hash.new { |hash, key| hash[key] = BigDecimal('0') }
    source_lines.each do |(_, detail_id, line)|
      begin
        units = BigDecimal(DetalleFacturaNota.calcular_cantidad_en_unidades(line).to_s)
        raise CreationError, 'La cantidad devuelta debe ser un número finito no negativo.' unless units.finite? && units >= 0
        pending_by_source[detail_id] += units
      rescue DetalleFacturaNota::CantidadEnUnidadesError => error
        raise CreationError, error.message
      rescue ArgumentError, TypeError
        raise CreationError, 'La cantidad devuelta debe ser un número decimal válido.'
      end
    end

    pending_by_source.each do |detail_id, pending_units|
      sold_units_value = details_by_id.fetch(detail_id).cantidad_en_unidades
      raise CreationError, 'La factura seleccionada no conserva la cantidad en unidad base necesaria para validar la devolución.' if sold_units_value.blank?

      sold_units = BigDecimal(sold_units_value.to_s)
      raise CreationError, 'La factura seleccionada tiene una cantidad base no válida.' unless sold_units.finite? && sold_units >= 0
      if returned_by_source[detail_id] + pending_units > sold_units
        raise CreationError, 'La cantidad devuelta en unidad base supera la cantidad facturada disponible.'
      end
    end

    true
  end

  def self.validar_totales_aplicaciones!(total_nota, applications)
    total_aplicaciones = 0
    applications.each do |application|
      lineas = application[:detalles_facturas_notas] || application['detalles_facturas_notas'] || []
      raise CreationError, 'Cada aplicación debe incluir una lista de detalles válida.' unless lineas.is_a?(Array)

      total_aplicacion = centavos_nota!(application[:total] || application['total'], 'El importe de la factura aplicada')
      total_detalles = lineas.sum do |linea|
        centavos_nota!(linea[:total] || linea['total'], 'El importe de un detalle de nota')
      end
      unless total_aplicacion == total_detalles
        raise CreationError, 'El total de cada aplicación debe coincidir con la suma de sus detalles, redondeada a centavos.'
      end

      total_aplicaciones += total_aplicacion
    end

    unless centavos_nota!(total_nota, 'El total de la nota') == total_aplicaciones
      raise CreationError, 'El total de la nota debe coincidir con la suma de las facturas aplicadas, redondeada a centavos.'
    end
  end

  def self.validar_creditos_acumulados!(applications, invoices)
    credit_note_types = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
    invoices_by_id = invoices.index_by(&:id)
    pending_by_invoice = Hash.new(0)
    applications.each do |application|
      invoice_id = (application[:cabecera_factura_id] || application['cabecera_factura_id']).to_i
      factura = invoices_by_id[invoice_id]
      next unless factura&.tipo.to_s.downcase == 'venta'

      pending_by_invoice[invoice_id] += centavos_nota!(application[:total] || application['total'], 'El importe de la factura aplicada').abs
    end
    return true if pending_by_invoice.empty?

    previous_by_invoice = Hash.new(0)
    FacturaAplicada.joins(:nota)
      .where(cabecera_factura_id: pending_by_invoice.keys, notas: { tipo_factura_id: credit_note_types })
      .where('(notas.estado = TRUE OR notas.id IN (?))', pending_credit_note_ids)
      .order(:id).lock('FOR UPDATE OF facturas_aplicadas').each do |application|
        previous_by_invoice[application.cabecera_factura_id] += centavos_nota!(application.total, 'El crédito activo anterior').abs
      end

    pending_by_invoice.each do |invoice_id, pending_cents|
      factura = invoices_by_id.fetch(invoice_id)
      invoiced_cents = centavos_nota!(factura.total_factura, 'El total de la factura').abs
      if previous_by_invoice[invoice_id] + pending_cents > invoiced_cents
        raise CreationError, "El crédito activo acumulado supera el total de la factura de venta ##{invoice_id}."
      end
    end
    true
  end

  def self.pending_credit_note_ids
    Inventario::IdempotencyRequest.where(entity_type: 'nota', action: 'create')
      .where("response_payload->>'state' IN (?)", %w[prepared submitted retrying accepted_pending_apply uncertain])
      .where.not(record_id: 0).select(:record_id)
  end

  def self.validar_nota_credito_sin_faltantes!(nota)
    return true unless [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i).include?(nota.tipo_factura_id.to_i)

    factura_ids = FacturaAplicada.where(nota_id: nota.id).order(:cabecera_factura_id).pluck(:cabecera_factura_id).uniq
    facturas = CabeceraFactura.where(id: factura_ids).order(:id).lock.to_a
    raise CreationError, 'Una factura aplicada a la nota ya no existe.' unless facturas.map(&:id) == factura_ids.sort

    ids_venta = facturas.select { |factura| factura.tipo.to_s.downcase == 'venta' }.map(&:id)
    if FaltanteInventarioValorizado.facturas_venta_con_faltantes?(ids_venta)
      raise CreationError, FaltanteInventarioValorizado::NOTA_CREDITO_BLOQUEADA_MESSAGE
    end
    true
  end

  def self.centavos_nota!(value, label)
    amount = BigDecimal(value.to_s)
    raise CreationError, "#{label} debe ser un importe decimal finito." unless amount.finite?

    (amount * 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
  rescue ArgumentError, TypeError, FloatDomainError
    raise CreationError, "#{label} debe ser un importe decimal válido."
  end

  def self.credit_note_allocation_write_allowed?(nota)
    return false unless nota&.id.present?

    type_id = nota.tipo_factura_id.to_i
    normal_credit_id = TiposNotasId.credito&.to_i
    electronic_credit_id = TiposNotasId.credito_electronica&.to_i
    if normal_credit_id.present? && type_id == normal_credit_id
      nota.estado?
    elsif electronic_credit_id.present? && type_id == electronic_credit_id
      credit_note_pending_ids.where(record_id: nota.id)
        .where("response_payload->>'state' = ?", 'prepared').exists?
    else
      false
    end
  end

  def self.credit_note_pending_ids
    pending_credit_note_ids
  end

  def self.persist_nota_details!(nota)
    nota.facturas_aplicadas.each do |factura_aplicada|
      factura_aplicada.nota = nota
      factura_aplicada.save!
      factura_aplicada.detalles_facturas_notas.each do |detalle|
        detalle.factura_aplicada = factura_aplicada
        detalle.save!
      end
    end
    Response.new
  rescue ActiveRecord::RecordInvalid => error
    response = Response.new
    response.add_msgs(error.record.errors.full_messages)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  def self.persistir_asignaciones_despachos!(nota, params)
    response = Response.new
    credit_note_types = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i)
    return response unless credit_note_types.include?(nota.tipo_factura_id.to_i)

    applications_params = read_param(params, :facturas_aplicadas)
    return response unless applications_params.is_a?(Array)

    params_by_invoice = applications_params.index_by do |application|
      read_param(application, :cabecera_factura_id).to_i
    end
    nota.facturas_aplicadas.includes(detalles_facturas_notas: { detalle_factura: :cabecera_factura }).each do |application|
      application_params = params_by_invoice[application.cabecera_factura_id]
      raise CreationError, 'No se encontró el payload de la factura aplicada para validar sus despachos.' unless application_params

      line_params = read_param(application_params, :detalles_facturas_notas)
      raise CreationError, 'Debe enviar una lista de detalles válida para la factura aplicada.' unless line_params.is_a?(Array)
      line_params_by_source = line_params.index_by { |line| read_param(line, :detalle_factura_id).to_i }

      application.detalles_facturas_notas.each do |note_detail|
        source = note_detail.detalle_factura
        invoice = source&.cabecera_factura
        source_params = line_params_by_source[note_detail.detalle_factura_id]
        raise CreationError, 'No se encontró el payload de una línea aplicada.' unless source_params

        allocation_payload = read_param(source_params, :asignaciones_despachos)
        tiene_asignaciones_factura = invoice.present? && !invoice.is_adelantada? &&
          AsignacionConduceFactura.exists?(detalle_factura_id: source.id)
        if tiene_asignaciones_factura
          begin
            AsignacionDespachoNotaCredito.factura_normal_tiene_despachos!(source)
          rescue AsignacionDespachoNotaCredito::Error => error
            raise CreationError, error.message
          end
        end
        if tiene_asignaciones_factura && (nota.tipo_factura_id.to_i != TiposNotasId.credito.to_i ||
            nota.serie.to_s == SerieFactura.electronica.to_s)
          raise CreationError, 'Los despachos independientes asignados solo admiten notas de crédito normales; eCF y otros tipos requieren una integración fiscal completa.'
        end
        factura_normal_con_despachos = invoice.present? && !invoice.is_adelantada? &&
          nota.tipo_factura_id.to_i == TiposNotasId.credito.to_i &&
          tiene_asignaciones_factura
        requires_allocation = note_detail.cantidad_en_unidades.to_d.positive? &&
          ((Inventario::MovimientoFisico.inventariable?(note_detail.articulo) && invoice&.is_adelantada? &&
            invoice.evento_salida_factura_adelantada == 'al_conducir') || factura_normal_con_despachos)
        if requires_allocation
          unless application.cabecera_factura_id == invoice.id && allocation_payload.is_a?(Array)
            raise CreationError, 'La devolución de una factura adelantada requiere asignar explícitamente sus unidades a los despachos disponibles.'
          end
          AsignacionDespachoNotaCredito.persistir_lote!(
            detalle_factura_nota: note_detail,
            asignaciones: allocation_payload
          )
        elsif allocation_payload.present?
          raise CreationError, 'No se aceptan asignaciones de despacho para esta línea de factura.'
        end
      end
    end
    response
  rescue AsignacionDespachoNotaCredito::Error, ActiveRecord::RecordInvalid => error
    response.add_msg(error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  rescue CreationError => error
    response.add_msg(error.message)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  def self.normalizar_payload_asignaciones_faltantes!(params)
    payload = read_param(params, :asignaciones_faltantes)
    if payload.respond_to?(:to_unsafe_h)
      payload = payload.to_unsafe_h
    end
    raise CreationError, 'Las asignaciones de faltantes deben ser un objeto indexado por detalle de factura.' unless
      payload.nil? || payload.is_a?(Hash)
    payload_por_detalle = (payload || {}).each_with_object({}) do |(detalle_id, segmentos), result|
      id = detalle_id.to_i
      raise CreationError, 'El identificador de detalle de factura de una asignación no es válido.' unless id.positive?
      result[id] = segmentos
    end

    payload_por_detalle
  rescue Inventario::AsignadorFaltantesNotaCredito::Error => error
    raise CreationError, error.message
  end
  private_class_method :normalizar_payload_asignaciones_faltantes!

  def self.read_param(params, key)
    return nil unless params.respond_to?(:key?)
    return params[key] if params.key?(key)

    params[key.to_s]
  end

  def self.replay_nota_request(request, params = {}, idempotency_key = nil, is_electronica: false)
    payload = request.response_payload
    state = payload['state']
    return Response.new(nil, payload['status'] || HTTP_STATUS_CODE[:ok], payload['data'], payload['msg'] || []) if %w[succeeded failed].include?(state)

    if is_electronica && request.record_id.to_i.positive? && Contabilidad::ReservaNotaCreditoVentaFx::ESTADOS.include?(state)
      nota = Nota.find(request.record_id)
      if Contabilidad::ReservaNotaCreditoVentaFx.nota_fx?(nota)
        return Contabilidad::ReservaNotaCreditoVentaFx.reconciliar!(nota.id) || respuesta_nota_fx_pendiente(nota)
      end
    end

    if state == 'accepted_pending_apply'
      return finalizar_nota_electronica_aceptada!(request: request, idempotency_key: idempotency_key)
    end

    if state == 'pending' && is_electronica && request.record_id.to_i.zero?
      return create_nota_electronica_durable(params, request: request, idempotency_key: idempotency_key)
    end

    if state == 'prepared' && request.record_id.present? && request.record_id.to_i.positive?
      nota = Nota.find(request.record_id)
      return create_nota_electronica_durable(params, request: request, idempotency_key: idempotency_key) if nota.dgii_send_job

      return enviar_nota_electronica_durable!(nota, request: request, idempotency_key: idempotency_key)
    end

    if state == 'retrying' && request.record_id.present? && request.record_id.to_i.positive?
      nota = Nota.find(request.record_id)
      unless request.response_payload['retry_sequence_reserved'] == true || reasignar_secuencia_dgii_durable!(nota, request: request)
        response = Response.new
        response.add_msg('No se pudo reservar la siguiente secuencia fiscal; la nota queda bloqueada para revisión.')
        response.set_status(HTTP_STATUS_CODE[:conflict])
        return response
      end
      return enviar_nota_electronica_durable!(nota.reload, request: request, idempotency_key: idempotency_key)
    end

    if state == 'submitted'
      dgii_response = payload['dgii_response'] || {}
      dgii_data = dgii_response['data'] || {}
      if dgii_response['known'] && dgii_response['accepted'] == false && dgii_data['secuenciaUtilizada'] == true &&
         payload['sequence_retries'].to_i < 5
        claimed = claim_dgii_sequence_retry!(request, attempt: payload['dgii_attempt'].to_i)
        return replay_nota_request(request, {}, idempotency_key, is_electronica: true) if claimed
        current_payload = request.reload.response_payload
        return replay_nota_request(request, {}, idempotency_key, is_electronica: true) if current_payload['state'] != 'submitted'
      end
      reconciled = reconciliar_submission_receipt!(request: request, idempotency_key: idempotency_key)
      return reconciled if reconciled
    end

    response = Response.new
    response.add_msg(
      state == 'uncertain' ?
        'DGII pudo haber recibido esta nota, pero su resultado no es confirmable. El sistema no la reenviará; revise el estado con DGII o soporte.' :
        'Esta nota ya está en proceso. El sistema no volverá a enviarla; consulte su estado con soporte si no se confirma.'
    )
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  def self.respuesta_nota_fx_pendiente(nota)
    response = Response.new
    response.set_data(nota.reload, { all: true, dgii_send_job_id: true, dgii_print_mode: true })
    response.add_msg('La nota quedó reservada hasta confirmar el resultado fiscal; no se reenviará.')
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  def self.persist_nota_request_result!(request:, state:, response:, record_id:)
    request.lock!
    request.update!(
      record_id: record_id,
      response_payload: {
        state: state,
        status: response.get_status,
        data: response.get_data,
        msg: response.get_msgs
      }
    )
  end

  def self.finalize_nota_request!(request:, state:, response:, record_id:)
    Inventario::IdempotencyRequest.transaction do
      Inventario::Ledger.lock!
      request.lock!
      current_state = request.response_payload['state']
      next unless current_state == 'pending'

      uncertain = state == 'uncertain'
      message = 'DGII pudo haber recibido esta nota, pero su resultado no es confirmable. El sistema no la reenviará; revise el estado con DGII o soporte.'
      request.update!(
        record_id: record_id,
        response_payload: {
          state: state,
          status: uncertain ? HTTP_STATUS_CODE[:conflict] : response.get_status,
          data: uncertain ? nil : response.get_data,
          msg: uncertain ? [message] : response.get_msgs
        }
      )
    end
  end

  def self.apply_nota_balances_and_stock!(nota, params, idempotency_key, asignaciones_faltantes: {}, payload_faltantes: {})
    response = Response.new
    credit_note = [TiposNotasId.credito, TiposNotasId.credito_electronica].include?(nota.tipo_factura_id)
    debit_note = [TiposNotasId.debito, TiposNotasId.debito_electronica].include?(nota.tipo_factura_id)

    saldo_contado = system_has_contabilidad == true && credit_note && Contabilidad::SaldoFavorNotaVentaContado.aplica?(nota)
    if nota.cliente_id && credit_note && !saldo_contado
      response = Cliente.calculate_balance_cliente(nota.cliente_id, nota.total.to_f.abs, '-', true)
    elsif nota.cliente_id && debit_note
      response = Cliente.calculate_balance_cliente(nota.cliente_id, nota.total.to_f.abs, '+')
    end
    return response unless response.status_valid

    nota.facturas_aplicadas.each do |factura_aplicada|
      response = factura_aplicada.procesos_facturas_aplicadas(factura_aplicada, nota)
      return response unless response.status_valid

      next unless credit_note

      factura_aplicada.detalles_facturas_notas.each do |detalle|
        next unless BigDecimal(detalle.cantidad_en_unidades.to_s).positive?

        if Inventario::AsignadorFaltantesNotaCredito.requiere_asignacion?(detalle.detalle_factura)
          plan = asignaciones_faltantes[detalle.id]
          raise CreationError, FaltanteInventarioValorizado::NOTA_CREDITO_BLOQUEADA_MESSAGE unless plan.is_a?(Array) && plan.any?
          begin
            Inventario::AsignadorFaltantesNotaCredito.new.procesar_linea!(
              nota: nota,
              detalle: detalle,
              segmentos: payload_faltantes.fetch(detalle.detalle_factura_id),
              actor: nota.user,
              request_key_prefix: "nota:#{idempotency_key}:detalle:#{detalle.id}:faltantes"
            )
          rescue Inventario::AsignadorFaltantesNotaCredito::Error => error
            response.add_msg(error.message)
            response.set_status(HTTP_STATUS_CODE[:conflict])
            return response
          end
          next
        end

        line_fingerprint = Inventario::Idempotency.fingerprint({
          nota_id: nota.id,
          detalle_factura_nota_id: detalle.id,
          detalle_factura_id: detalle.detalle_factura_id,
          articulo_id: detalle.articulo_id,
          cantidad_en_unidades: detalle.cantidad_en_unidades,
          fecha_efectiva: nota.fecha_equivalente,
          actor_id: get_current_user[:id]
        })
        response = MovimientosInventario.movimientos_de_inventario(
          detalle,
          '+',
          nota.fecha_equivalente,
          TiposNotas.get_tipo(nota.tipo_factura_id),
          nota,
          origen: nota,
          detalle_origen: detalle,
          evento: 'nota_credito_devolucion',
          request_key: "nota:#{idempotency_key}:detalle:#{detalle.id}:devolucion",
          request_fingerprint: line_fingerprint
        )
        return response unless response.status_valid

        factura_origen = detalle.detalle_factura&.cabecera_factura
        factura_linea = detalle.detalle_factura
        factura_normal_con_despachos = factura_origen.present? && !factura_origen.is_adelantada? &&
          nota.tipo_factura_id.to_i == TiposNotasId.credito.to_i &&
          AsignacionConduceFactura.exists?(detalle_factura_id: factura_linea&.id)
        requiere_asignaciones_despacho = (factura_origen&.is_adelantada? &&
          factura_origen.evento_salida_factura_adelantada == 'al_conducir') || factura_normal_con_despachos
        if requiere_asignaciones_despacho &&
            (Inventario::MovimientoFisico.inventariable?(detalle.articulo) || factura_normal_con_despachos)
          begin
            Inventario::DevolucionVentaValorizada.new.registrar_asignaciones_despacho!(
              nota: nota,
              detalle: detalle,
              actor: nota.user
            )
          rescue Inventario::DevolucionVentaValorizada::Error => error
            response.add_msg(error.message)
            response.set_status(HTTP_STATUS_CODE[:conflict])
            return response
          end
        elsif Inventario::DevolucionVentaValorizada.salida_wac_existente?(detalle: detalle)
          begin
            Inventario::DevolucionVentaValorizada.new.registrar!(
              nota: nota,
              detalle: detalle,
              actor: nota.user,
              request_key: "nota:#{idempotency_key}:detalle:#{detalle.id}:wac-devolucion"
            )
          rescue Inventario::DevolucionVentaValorizada::Error => error
            response.add_msg(error.message)
            response.set_status(HTTP_STATUS_CODE[:conflict])
            return response
          end
        elsif system_has_contabilidad == true && Inventario::MovimientoFisico.inventariable?(detalle.articulo)
          response.add_msg('El módulo contable está activo, pero la factura origen no tiene una salida WAC verificable para la devolución.')
          response.set_status(HTTP_STATUS_CODE[:conflict])
          return response
        elsif Inventario::MovimientoFisico.inventariable?(detalle.articulo) &&
            Inventario::DevolucionVentaValorizada.ledger_wac_existente?(articulo_id: detalle.articulo_id)
          response.add_msg('El artículo ya tiene un ledger WAC, pero la factura origen no conserva una salida valorizada verificable; la devolución requiere diagnóstico para evitar desalinear inventario físico y valorizado.')
          response.set_status(HTTP_STATUS_CODE[:conflict])
          return response
        end
      end
    end

    response
  rescue ArgumentError, TypeError => error
    response.add_msg(error.message)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  def self.aplicar_estado_facturas_credito_confirmado!(nota)
    response = Response.new
    credit_note_types = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
    return response unless credit_note_types.include?(nota.tipo_factura_id)

    nota.facturas_aplicadas.includes(:cabecera_factura).each do |application|
      factura = application.cabecera_factura
      next unless factura.tipo.to_s.downcase == 'venta'

      factura.estado = CabeceraFactura.estado_venta_tras_creditos(factura, nota)
      unless factura.save!
        response.add_msgs(factura.errors.to_a)
        response.set_status(HTTP_STATUS_CODE[:conflict])
        return response
      end
    end
    response
  rescue ActiveRecord::RecordInvalid => error
    response.add_msgs(error.record.errors.to_a)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  private_class_method :lock_invoice_rows_and_validate_returns!, :persist_nota_details!, :apply_nota_balances_and_stock!,
    :persistir_asignaciones_despachos!, :read_param,
    :respuesta_conflicto,
    :reasignar_secuencia_dgii_durable!, :claim_dgii_sequence_retry!, :persist_dgii_response_receipt!, :persistir_respuesta_dgii_en_nota!, :reconciliar_submission_receipt!,
    :validar_totales_aplicaciones!, :validar_creditos_acumulados!, :centavos_nota!,
    :pending_credit_note_ids,
    :aplicar_estado_facturas_credito_confirmado!,
    :replay_nota_request, :respuesta_nota_fx_pendiente, :persist_nota_request_result!, :finalize_nota_request!

  private_class_method def self.reasignar_secuencia_dgii(nota, data_secuencias)
    paquete = data_secuencias[:actual_paquete_comprobante]
    return false unless paquete && paquete[:id]

    res = SecuenciaComprobante.aumentar_secuencia_comprobante(paquete[:id])
    return false unless res.status_valid

    paquete.reload
    comprobante = nota.numero_comprobante.to_s
    nota.numero_comprobante = comprobante.sub(/\d{10}\z/, format('%010d', paquete.secuencia))
    return false unless nota.save!

    data_secuencias[:numero_comprobante] = nota.numero_comprobante
    true
  end

  # ===================================================================================================================================================

  def revert_movimientos_facturas
    if cliente_id
      operation = tipo_nota == TiposNotas.credito ? '+' : '-'
      result = Cliente.calculate_balance_cliente(cliente_id, total.to_d.abs, operation, true)
      return result unless result.status_valid
    end

    facturas_aplicadas.order(:cabecera_factura_id).each do |factura_aplicada|
      result = factura_aplicada.cabecera_factura.with_lock do
        factura_aplicada.cabecera_factura.retirar_nota_a_cabecera_factura(factura_aplicada)
      end
      return result unless result.status_valid
    end

    return Response.new
  end

  # ===================================================================================================================================================
  def tipo_nota
    return TiposNotas.get_tipo(self.tipo_factura_id)
  end

  # ===================================================================================================================================================
  def self.check_facturas(params, is_electronica: false)
    res            = Response.new
    obj_response   = {:no_cliente_nombre => nil, :no_cliente_direccion => nil, :no_cliente_rnc => nil, :is_same_client => true, :all_facturas_active => true }


    unless params[:facturas_aplicadas].present?
      res.add_msg('Debe especificar las facturas a aplicar.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.set_data(obj_response)
      return res
    end

    for factura_aplicada in params[:facturas_aplicadas]
      cabecera     = CabeceraFactura.find_by_id(factura_aplicada[:cabecera_factura_id])

      if cabecera.nil? || cabecera.estado == false
        obj_response[:all_facturas_active]       = false
        break
      else
        if cabecera.cliente_id != params[:cliente_id]
          obj_response[:is_same_client]          = false
          break
        end

        if !cabecera.NoCliente_nombre.nil?
          documento_actual = normalizar_documento_cliente_casual(cabecera.NoCliente_rnc)
          documento_actual = nil if documento_actual.blank?
          documento_previo = normalizar_documento_cliente_casual(obj_response[:no_cliente_rnc])
          documento_previo = nil if documento_previo.blank?

          if !obj_response[:no_cliente_nombre].nil? && (cabecera.NoCliente_nombre != obj_response[:no_cliente_nombre] || (documento_actual.present? && documento_previo.present? && documento_actual != documento_previo))
            obj_response[:is_same_client]         = false
            break
          else
            obj_response[:no_cliente_nombre]      = cabecera.NoCliente_nombre
            obj_response[:no_cliente_direccion]   = cabecera.NoCliente_direccion
            obj_response[:no_cliente_rnc]         = cabecera.NoCliente_rnc if cabecera.NoCliente_rnc.present?
          end

        end

        unless Nota.factura_permite_nota_electronica?(cabecera, is_electronica: is_electronica)
          obj_response[:facturas_validas_para_dgii] = false
          break
        end
      end
    end

    res.add_msg('Solo se le pueden realizar notas a facturas activas.') unless obj_response[:all_facturas_active]

    res.add_msg('Todas las facturas deben de ser del mismo cliente.') unless obj_response[:is_same_client]

    res.add_msg('Solo se pueden realizar notas electrónicas a facturas con comprobante, fecha de emisión válida y, si son electrónicas, aceptadas por DGII.') unless obj_response[:facturas_validas_para_dgii] != false

    res.set_status(HTTP_STATUS_CODE[:conflict]) if !obj_response[:is_same_client] || !obj_response[:all_facturas_active] || obj_response[:facturas_validas_para_dgii] == false

    res.set_data(obj_response)
    return res
  end

  def self.factura_permite_nota_electronica?(factura, is_electronica: false)
    return true unless is_electronica

    return false unless factura.numero_comprobante.present? && factura.fecha_equivalente.present?
    return true unless factura.serie == SerieFactura.electronica

    fiscal_status = factura.dgii_fiscal_status
    return %w[accepted accepted_conditional].include?(fiscal_status) if fiscal_status.present?
    return false if factura.dgii_send_status.present?

    ['aceptado', 'aceptado condicional'].include?(factura.is_aceptada.to_s.strip.downcase)
  end

  def self.dgii_microservice_enabled?
    ActiveModel::Type::Boolean.new.cast(ENV.fetch('USE_DGII_MICROSERVICE', 'true'))
  end

  def self.normalizar_documento_cliente_casual(documento)
    documento.to_s.gsub(/[^0-9]/, '')
  end

  # ===================================================================================================================================================

  def self.find_secuencias(params, tipo_de_factura:, is_electronica:)
    res = Response.new

    data_secuencias = {
      :actual_paquete_comprobante => nil,
      :actual_secuencia_nota   => nil,
      :numero_documento           => nil,
      :numero_comprobante         => nil,
    }


    res_actual_paquete                            = SecuenciaComprobante.get_paquete_rnc_by_estado(params[:tipo_factura_id], true)

    return res_actual_paquete unless res_actual_paquete.status_valid

    data_secuencias[:actual_paquete_comprobante]  = res_actual_paquete.get_data
    next_secuencia_comprobante                    = data_secuencias[:actual_paquete_comprobante][:secuencia]


    data_secuencias[:actual_secuencia_nota]       = SecuenciaFactura.bloquear(tipo_de_factura.id)
    if data_secuencias[:actual_secuencia_nota].nil?
      res.add_msg('No existe la secuencia para este tipo de nota; contacte a soporte.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    data_secuencias[:numero_documento]            = (data_secuencias[:actual_secuencia_nota][:secuencia] || 0) + 1

    numero_comprobante                            = Nota.format_comprobante(
      next_secuencia_comprobante, tipo_de_factura: tipo_de_factura, is_electronica: is_electronica
    )
    data_secuencias[:numero_comprobante]          = numero_comprobante

    

    res.set_data(data_secuencias)
    return res
  end

  # ===================================================================================================================================================

  def self.format_comprobante(next_secuencia_comprobante, tipo_de_factura:, is_electronica:)
    serie_indicator = is_electronica ? 'E' : 'B'
    secuencial_length = is_electronica ? '10' : '8'
    "#{serie_indicator}#{tipo_de_factura.referencia}#{format("%0#{secuencial_length}d", next_secuencia_comprobante)}"
  end

  # ===================================================================================================================================================

  def self.makeIdentificador(nota, cantidad_detalles = 0)
    fecha = nota.fecha_equivalente.kind_of?(String) ? DateTime.parse(nota.fecha_equivalente) : nota.fecha_equivalente

    array = [
      {value: "#{"%04d" % (nota.cliente_id || 0)}".reverse},
      {value: "#{"%04d" % nota.user_id}"},
      {value: "#{"%04d" % cantidad_detalles == 0 ? cantidad_detalles : nota.facturas_aplicadas.length }".reverse},
      {value: "#{nota.id} ".reverse},
      {value: "#{fecha.to_i} ".reverse},
  ]

    identificador = ""

    array.each do | item |
      identificador += "#{item[:value]}"
    end

    return identificador
  end

  # ===================================================================================================================================================
  def self.update_secuencias(data_secuencias, increment_secuencia_comprobante:)
    res   = Response.new

    if data_secuencias[:actual_secuencia_nota].update({ secuencia: data_secuencias[:numero_documento] })
      res_aumento  = nil
      if increment_secuencia_comprobante
        res_aumento  = SecuenciaComprobante.aumentar_secuencia_comprobante(data_secuencias[:actual_paquete_comprobante][:id]) if data_secuencias[:actual_paquete_comprobante][:is_paquete]
      end

      unless res_aumento.nil?
        unless res_aumento.status_valid
          res.add_msgs(res_aumento.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
      end

    else
      res.add_msg("Error actualizando la tabla de secuencia de notas")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ===================================================================================================================================================
  def self.anular_nota(params)
    res = Response.new
    nota_id = params[:id] || params.dig(:nota, :id)
    idempotency_key = nil
    actor = get_current_user
    actor_id = actor.respond_to?(:id) ? actor.id : (actor.respond_to?(:[]) ? (actor[:id] || actor['id']) : nil)

    begin
      idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :nota)
      reason = (params[:motivo_anulacion] || params.dig(:nota, :motivo_anulacion)).to_s.strip
      raise Inventario::Idempotency::Error, 'Debe indicar el motivo de la anulación.' if reason.blank?
      raise Inventario::Idempotency::Error, 'No se pudo identificar al usuario que solicita la anulación.' if actor_id.blank?

      fingerprint = Inventario::Idempotency.fingerprint(
        'nota_id' => nota_id.to_i,
        'motivo_anulacion' => reason,
        'actor_id' => actor_id.to_i
      )
    rescue Inventario::Idempotency::Error => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    begin
      Nota.transaction do
        Inventario::Ledger.lock!
        receipt = Inventario::Idempotency.find_request!(
          entity_type: 'nota', action: 'cancel', key: idempotency_key, fingerprint: fingerprint
        )
        if receipt
          res = replay_nota_cancellation_request(receipt)
          next
        end

        nota = Nota.lock.find_by(id: nota_id)
        raise ActiveRecord::RecordNotFound, 'No se encontró la nota solicitada.' unless nota
        if nota.anulada_at.present?
          raise Inventario::Idempotency::Conflict, 'La nota ya está anulada.'
        end
        unless nota.estado
          raise Inventario::Idempotency::Conflict, 'La nota no está activa y no se puede anular desde este flujo.'
        end
        validate_nota_cancellation_scope!(nota)

        aplicaciones = FacturaAplicada.where(nota_id: nota.id).order(:cabecera_factura_id, :id).to_a
        raise Inventario::Idempotency::Conflict, 'La nota no tiene facturas aplicadas para revertir.' if aplicaciones.empty?

        factura_ids = aplicaciones.map(&:cabecera_factura_id).uniq.sort
        Contabilidad::AdvisoryLock.acquire_cxc_fx_facturas!(factura_ids)
        Contabilidad::ReservaNotaCreditoVentaFx.exigir_sin_reserva!(factura_ids, excepto_nota_id: nota.id)
        # Aplicar un saldo toma primero el anticipo y luego la factura.
        AnticipoContable.where(nota_credito_id: nota.id).lock.load
        facturas = CabeceraFactura.where(id: factura_ids).order(:id).lock.to_a
        raise Inventario::Idempotency::Conflict, 'Una factura aplicada a la nota ya no existe.' unless facturas.map(&:id) == factura_ids
        nota_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i).include?(nota.tipo_factura_id.to_i)
        tiene_faltantes = nota_credito && FaltanteInventarioValorizado.facturas_venta_con_faltantes?(
          facturas.select { |factura| factura.tipo.to_s.downcase == 'venta' }.map(&:id)
        )
        anular_con_faltantes = false
        if tiene_faltantes
          unless Inventario::AnuladorNotaConFaltantes.operativa?
            raise Inventario::Idempotency::Conflict, FaltanteInventarioValorizado::NOTA_CREDITO_BLOQUEADA_MESSAGE
          end
          anular_con_faltantes = true
        end
        facturas_por_id = facturas.index_by(&:id)
        if [TiposNotasId.debito, TiposNotasId.debito_electronica].compact.map(&:to_i).include?(nota.tipo_factura_id.to_i) &&
            facturas.any? { |f| f.detalle_recibos.exists? ||
              RetencionAplicadaContable.activas.exists?(cabecera_factura_id: f.id) ||
              AjusteCobroContable.activas.exists?(cabecera_factura_id: f.id) ||
              AplicacionAnticipoContable.where(cabecera_factura_id: f.id)
                .where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id)).exists? }
          raise Inventario::Idempotency::Conflict, 'Revierta los cobros, anticipos y retenciones antes de anular la nota de débito.'
        end

        aplicaciones = FacturaAplicada.where(nota_id: nota.id).order(:cabecera_factura_id, :id).lock.to_a
        unless aplicaciones.map(&:cabecera_factura_id).uniq.sort == factura_ids
          raise Inventario::Idempotency::Conflict, 'Las facturas aplicadas cambiaron durante la anulación.'
        end

        detalles_nota = DetalleFacturaNota.where(factura_aplicada_id: aplicaciones.map(&:id)).order(:id).lock.to_a
        detalles_origen_ids = detalles_nota.map(&:detalle_factura_id).uniq.sort
        detalles_origen = DetalleFactura.where(id: detalles_origen_ids).order(:id).lock.to_a
        raise Inventario::Idempotency::Conflict, 'Un detalle de factura aplicado a la nota ya no existe.' unless detalles_origen.map(&:id) == detalles_origen_ids
        detalles_origen_por_id = detalles_origen.index_by(&:id)
        detalles_nota.each do |detalle|
          source_detail = detalles_origen_por_id[detalle.detalle_factura_id]
          unless source_detail && source_detail.articulo_id == detalle.articulo_id &&
                 source_detail.cabecera_factura_id == detalle.factura_aplicada.cabecera_factura_id
            raise Inventario::Idempotency::Conflict, 'Una línea de la nota no coincide exactamente con el detalle de factura que originó la aplicación.'
          end
        end

        credit_note = nota.tipo_factura_id.to_i == TiposNotasId.credito
        fecha_anulacion = Time.current
        if anular_con_faltantes
          plan_faltantes = Inventario::PreflightAnulacionNotaConFaltantes.prevalidar!(
            nota: nota, fecha_efectiva: fecha_anulacion.to_date
          )
          validate_shortfall_cancellation_coverage!(nota, detalles_nota, plan_faltantes)
          validate_shortfall_invoices_unpaid!(facturas)
          reversals = []
          valued_reversals = []
        else
          reversals = credit_note ? lock_note_source_movements!(nota, detalles_nota) : []
          valued_reversals = credit_note ? lock_note_source_valued_movements!(nota, detalles_nota) : []
        end

        cliente = Cliente.lock.find_by(id: nota.cliente_id) if nota.cliente_id
        raise Inventario::Idempotency::Conflict, 'El cliente asociado a la nota ya no existe.' if nota.cliente_id && !cliente
        validate_nota_cancellation_balances!(nota, cliente, aplicaciones, facturas_por_id)

        if anular_con_faltantes
          actor = User.find(actor_id)
          Contabilidad::AsientosAutomaticos::NotaCreditoVenta.new.revertir!(
            nota: nota, fecha_efectiva: fecha_anulacion.to_date, motivo: reason, actor: actor
          )

          Inventario::AnuladorNotaConFaltantes.new.anular!(
            nota: nota, actor: actor, fecha_efectiva: fecha_anulacion.to_date,
            request_key: idempotency_key, motivo_anulacion: reason,
            finalizar_nota: lambda do |nota_a_finalizar, _fecha, key, motivo|
              if cliente && !AnticipoContable.exists?(nota_credito_id: nota_a_finalizar.id)
                response_cliente = Cliente.calculate_balance_cliente(cliente.id, nota_a_finalizar.total.to_d.abs, '+')
                unless response_cliente.status_valid
                  raise Inventario::Idempotency::Conflict,
                    response_cliente.get_msgs.to_a.join(' ').presence || 'No se pudo revertir el balance del cliente.'
                end
              end

              nota_a_finalizar.update!(estado: false, anulada_at: fecha_anulacion,
                anulada_por_id: actor_id.to_i, motivo_anulacion: motivo)

              aplicaciones.each do |aplicacion|
                factura = facturas_por_id.fetch(aplicacion.cabecera_factura_id)
                if !factura.is_contado || (factura.is_viaje && !factura.pagada)
                  factura.balance = ((factura.balance || 0).to_d + aplicacion.total.to_d.abs).truncate(2).to_f
                end
                recalcular_estado_factura_tras_anulacion!(factura)
                factura.tiene_nota = FacturaAplicada.joins(:nota)
                  .where(cabecera_factura_id: factura.id, notas: { estado: true })
                  .where.not(notas: { id: nota_a_finalizar.id }).exists?
                factura.save!
              end

              data = {
                id: nota_a_finalizar.id,
                estado: false,
                anulada_at: nota_a_finalizar.anulada_at,
                anulada_por_id: nota_a_finalizar.anulada_por_id,
                motivo_anulacion: nota_a_finalizar.motivo_anulacion
              }
              res.set_data(data)
              Inventario::Idempotency.store_request!(
                entity_type: 'nota', action: 'cancel', key: key, fingerprint: fingerprint,
                record_id: nota_a_finalizar.id, actor_id: actor_id.to_i,
                response_payload: { state: 'succeeded', status: res.get_status, data: res.get_data, msg: res.get_msgs }
              )
              true
            end
          )
          next
        end

        # Reverse stock first, then balances. Any failed reversal rolls back the
        # full cancellation, including its durable idempotency receipt.
        reversals.each do |detalle, movimiento_origen|
          articulo = detalle.articulo
          fingerprint_movimiento = Inventario::Idempotency.fingerprint(
            {
              nota_id: nota.id,
              detalle_factura_nota_id: detalle.id,
              movimiento_origen_id: movimiento_origen.id,
              motivo_anulacion: reason,
              actor_id: actor_id.to_i
            }
          )
          movimiento_response = MovimientosInventario.movimientos_de_inventario(
            {
              'articulo_id' => articulo.id,
              'cantidad' => movimiento_origen.cantidad,
              'cantidad_en_unidades' => movimiento_origen.cantidad_en_unidades,
              'medida' => movimiento_origen.medida,
              'motivo' => reason
            },
            '-', fecha_anulacion, TiposNotas.credito, nota,
            origen: nota,
            detalle_origen: detalle,
            reversa_de: movimiento_origen,
            evento: 'nota_credito_anulacion',
            request_key: "nota:cancel:#{idempotency_key}:movimiento:#{movimiento_origen.id}",
            request_fingerprint: fingerprint_movimiento
          )
          unless movimiento_response.status_valid
            raise Inventario::Idempotency::Conflict, movimiento_response.get_msgs.to_a.join(' ').presence || 'No se pudo revertir el movimiento de inventario de la nota.'
          end
        end

        valued_reversals.group_by { |_, movimiento| movimiento.articulo_id }.each_value do |filas_articulo|
          Inventario::LedgerValorizado.revertir_lote!(
            movimientos: filas_articulo.map(&:last),
            fecha_efectiva: fecha_anulacion.to_date,
            actor: nota.user,
            request_key_prefix: "nota:cancel:#{idempotency_key}:wac"
          )
        end

        if cliente && !(credit_note && AnticipoContable.exists?(nota_credito_id: nota.id))
          operador_cliente = credit_note ? '+' : '-'
          cliente_response = Cliente.calculate_balance_cliente(cliente.id, nota.total.to_d.abs, operador_cliente)
          unless cliente_response.status_valid
            raise Inventario::Idempotency::Conflict, cliente_response.get_msgs.to_a.join(' ').presence || 'No se pudo revertir el balance del cliente.'
          end
        end

        Contabilidad::AsientosAutomaticos::NotaCreditoVenta.new.revertir!(
          nota: nota,
          fecha_efectiva: fecha_anulacion.to_date,
          motivo: reason,
          actor: User.find(actor_id)
        )
        Contabilidad::AsientosAutomaticos::NotaDebitoVenta.new.revertir!(
          nota: nota, fecha_efectiva: fecha_anulacion.to_date, motivo: reason, actor: User.find(actor_id)
        )

        nota.update!(estado: false, anulada_at: fecha_anulacion, anulada_por_id: actor_id.to_i, motivo_anulacion: reason)

        aplicaciones.each do |aplicacion|
          factura = facturas_por_id.fetch(aplicacion.cabecera_factura_id)
          if !factura.is_contado || (factura.is_viaje && !factura.pagada)
            monto = aplicacion.total.to_d.abs
            balance = (factura.balance || 0).to_d
            factura.balance = (credit_note ? balance + monto : balance - monto).truncate(2).to_f
          end

          recalcular_estado_factura_tras_anulacion!(factura)
          factura.tiene_nota = FacturaAplicada.joins(:nota)
            .where(cabecera_factura_id: factura.id, notas: { estado: true })
            .where.not(notas: { id: nota.id }).exists?
          factura.save!
        end

        data = {
          id: nota.id,
          estado: false,
          anulada_at: nota.anulada_at,
          anulada_por_id: nota.anulada_por_id,
          motivo_anulacion: nota.motivo_anulacion
        }
        res.set_data(data)
        Inventario::Idempotency.store_request!(
          entity_type: 'nota', action: 'cancel', key: idempotency_key, fingerprint: fingerprint,
          record_id: nota.id, actor_id: actor_id.to_i,
          response_payload: { state: 'succeeded', status: res.get_status, data: res.get_data, msg: res.get_msgs }
        )
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict, Inventario::Ledger::Error,
           ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      res = Response.new
      res.add_msg(error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue StandardError => error
      Rails.logger.error("No se pudo anular nota #{nota_id}: #{error.message}")
      res = Response.new
      res.add_msg('No se pudo anular la nota; no se aplicaron cambios.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    res
  end

  def self.validate_nota_cancellation_scope!(nota)
    electronic_types = [TiposNotasId.credito_electronica, TiposNotasId.debito_electronica].compact
    if electronic_types.include?(nota.tipo_factura_id) || nota.serie == SerieFactura.electronica
      raise Inventario::Idempotency::Conflict, 'Las notas electrónicas deben anularse mediante el flujo fiscal de DGII; ese flujo aún no está disponible.'
    end

    create_receipt = Inventario::IdempotencyRequest.find_by(
      entity_type: 'nota', action: 'create', record_id: nota.id
    )
    create_payload = create_receipt&.response_payload || {}
    create_state = create_payload['state']
    if %w[pending prepared submitted retrying accepted_pending_apply uncertain].include?(create_state)
      raise Inventario::Idempotency::Conflict, 'La nota tiene una solicitud fiscal pendiente o incierta y no se puede anular hasta confirmar su estado.'
    end

    receipt_data = create_payload['data'].is_a?(Hash) ? create_payload['data'] : {}
    receipt_dgii_fields = %w[trackId fecha_hora_firma security_code xml_file_name qr_url_dgii].
      any? { |field| receipt_data[field].present? }
    dgii_fields = %w[trackId fecha_hora_firma security_code xml_file_name qr_url_dgii is_aceptada dgii_message].
      any? { |field| nota[field].present? }
    if dgii_fields || receipt_dgii_fields
      raise Inventario::Idempotency::Conflict, 'La nota contiene estado o evidencia de DGII y no puede anularse desde el flujo local.'
    end
  end

  def self.validate_shortfall_cancellation_coverage!(nota, detalles_nota, plan)
    unless plan[:resultado] == Inventario::PreflightAnulacionNotaConFaltantes::RESULTADO_HABILITADO &&
        plan[:anulacion_habilitada] == true && plan[:lineas].present?
      raise Inventario::Idempotency::Conflict, FaltanteInventarioValorizado::NOTA_CREDITO_BLOQUEADA_MESSAGE
    end

    asignaciones_por_detalle = plan[:lineas].index_by { |linea| linea.fetch(:detalle_factura_nota_id) }
    detalles_nota.each do |detalle|
      cantidad = detalle.cantidad_en_unidades.to_d
      asignaciones = asignaciones_por_detalle[detalle.id]
      articulo = Articulo.includes(:tipo_articulo).find_by(id: detalle.articulo_id)
      raise Inventario::Idempotency::Conflict, 'El artículo de la nota no existe.' unless articulo
      inventariable = Inventario::MovimientoFisico.inventariable?(articulo)

      if cantidad.positive? && inventariable && asignaciones.nil?
        raise Inventario::Idempotency::Conflict,
          'La anulación con faltantes solo admite notas donde cada línea inventariable positiva esté completamente asignada.'
      end

      expected_physical_ids = asignaciones ? asignaciones.fetch(:asignaciones).filter_map { |row| row[:movimiento_fisico_id] }.sort : []
      expected_wac_ids = asignaciones ? asignaciones.fetch(:asignaciones).filter_map { |row| row[:movimiento_wac_id] }.sort : []
      physical_ids = MovimientosInventario.where(origen_type: 'Nota', origen_id: nota.id,
        origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: detalle.id).order(:id).lock.pluck(:id)
      wac_ids = MovimientoInventarioValorizado.where(origen_type: 'Nota', origen_id: nota.id,
        origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: detalle.id).order(:id).lock.pluck(:id)

      unless physical_ids == expected_physical_ids && wac_ids == expected_wac_ids
        raise Inventario::Idempotency::Conflict,
          'Los movimientos físicos/WAC de la línea no coinciden exactamente con sus asignaciones; la anulación se bloqueó.'
      end
      if !inventariable && (physical_ids.any? || wac_ids.any?)
        raise Inventario::Idempotency::Conflict, 'Una línea no inventariable conserva movimientos de inventario inesperados.'
      end
    end

    true
  end

  def self.validate_shortfall_invoices_unpaid!(facturas)
    facturas.each do |factura|
      next unless factura.tipo.to_s.downcase == 'venta'

      if factura.is_contado || factura.pagada == true || factura.detalle_recibos.exists? ||
          PagoFacturaDetalle.exists?(cabecera_factura_id: factura.id)
        raise Inventario::Idempotency::Conflict,
          'No se anulan notas de ventas contado o con pagos/recibos desde el flujo de faltantes.'
      end
    end
    true
  end

  def self.lock_note_source_movements!(nota, detalles_nota)
    positive_details = detalles_nota.select do |detalle|
      raise Inventario::Idempotency::Conflict, 'Una nota de crédito legacy no conserva la cantidad devuelta en unidad base.' if detalle.cantidad_en_unidades.blank?

      detalle.cantidad_en_unidades.to_d.positive?
    end
    return [] if positive_details.empty?

    movements = MovimientosInventario.where(
      origen_type: 'Nota', origen_id: nota.id,
      origen_detalle_type: 'DetalleFacturaNota',
      origen_detalle_id: positive_details.map(&:id)
    ).order(:id).lock.to_a
    by_detail = movements.group_by(&:origen_detalle_id)

    positive_details.filter_map do |detalle|
      articulo = Articulo.includes(:tipo_articulo).find_by(id: detalle.articulo_id)
      raise Inventario::Idempotency::Conflict, 'El artículo de una devolución ya no existe.' unless articulo

      linked = by_detail[detalle.id] || []
      if linked.empty?
        inventariable = articulo.nombre != 'Transporte' && articulo.tipo_articulo&.tipo != TipoArticuloType.servicio
        next unless inventariable

        raise Inventario::Idempotency::Conflict, 'Esta nota de crédito no conserva un movimiento de inventario exacto para cada devolución; requiere revisión manual.'
      end
      unless linked.length == 1 && linked.first.evento == 'nota_credito_devolucion' && linked.first.reversa_de_id.nil?
        raise Inventario::Idempotency::Conflict, 'Esta nota de crédito no conserva un movimiento de inventario exacto para cada devolución; requiere revisión manual.'
      end
      original = linked.first
      if original.articulo_id != detalle.articulo_id || original.accion != OperadoresMovimiento.entrada ||
         original.cantidad_en_unidades.to_d != detalle.cantidad_en_unidades.to_d || original.reversa.present?
        raise Inventario::Idempotency::Conflict, 'El movimiento de inventario de origen no coincide con la devolución o ya fue revertido.'
      end

      [detalle, original]
    end.sort_by { |(_, movimiento)| movimiento.id }
  end

  def self.lock_note_source_valued_movements!(nota, detalles_nota)
    positive_details = detalles_nota.select do |detalle|
      raise Inventario::Idempotency::Conflict, 'Una nota de crédito legacy no conserva la cantidad devuelta en unidad base.' if detalle.cantidad_en_unidades.blank?

      detalle.cantidad_en_unidades.to_d.positive?
    end
    return [] if positive_details.empty?

    movements = MovimientoInventarioValorizado.where(
      origen_type: 'Nota', origen_id: nota.id,
      origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: positive_details.map(&:id),
      tipo: 'devolucion_venta', direccion: 'entrada', reversa_de_id: nil
    ).order(:id).lock.to_a
    by_detail = movements.group_by(&:origen_detalle_id)

    positive_details.flat_map do |detalle|
      fisico = MovimientosInventario.where(
        origen_type: 'Nota', origen_id: nota.id,
        origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: detalle.id,
        articulo_id: detalle.articulo_id, evento: 'nota_credito_devolucion', reversa_de_id: nil
      ).order(:id).lock.to_a
      articulo = Articulo.includes(:tipo_articulo).find_by(id: detalle.articulo_id)
      raise Inventario::Idempotency::Conflict, 'El artículo de la devolución ya no existe.' unless articulo
      next if fisico.empty? && !Inventario::MovimientoFisico.inventariable?(articulo)
      raise Inventario::Idempotency::Conflict, 'La nota no conserva su entrada física exacta para revertir la valorización.' unless fisico.one?

      linked = by_detail[detalle.id] || []
      factura = detalle.detalle_factura&.cabecera_factura
      factura_normal_con_despachos = factura.present? && !factura.is_adelantada? &&
        AsignacionConduceFactura.exists?(detalle_factura_id: detalle.detalle_factura_id)
      if (factura&.is_adelantada? && factura.evento_salida_factura_adelantada == 'al_conducir') || factura_normal_con_despachos
        asignaciones = AsignacionDespachoNotaCredito.where(detalle_factura_nota_id: detalle.id).includes(:detalle_conduce).order(:detalle_conduce_id).lock.to_a
        raise Inventario::Idempotency::Conflict, 'La nota no conserva sus asignaciones explícitas a despachos; requiere revisión manual.' if asignaciones.empty?
        if factura_normal_con_despachos
          begin
            AsignacionDespachoNotaCredito.factura_normal_tiene_despachos!(detalle.detalle_factura)
          rescue AsignacionDespachoNotaCredito::Error => error
            raise Inventario::Idempotency::Conflict, error.message
          end
        end
        total_asignado = asignaciones.sum { |asignacion| asignacion.cantidad_base.to_d }
        unless total_asignado == detalle.cantidad_en_unidades.to_d &&
               fisico.first.cantidad_en_unidades.to_d == total_asignado && OperadoresMovimiento.return_operador(fisico.first.accion) == '+'
          raise Inventario::Idempotency::Conflict, 'Las asignaciones de despacho no coinciden con la entrada física de la devolución.'
        end

        pares = asignaciones.map do |asignacion|
          unless asignacion.snapshot_contable_capturado? &&
              asignacion.valor_wac_devuelto.to_d.positive? &&
              asignacion.valor_funcional_cogs_devuelto.to_d >= 0
            raise Inventario::Idempotency::Conflict, 'La asignación no conserva un snapshot de costo capturado; la anulación requiere revisión manual.'
          end
          despacho = asignacion.detalle_conduce
          salida = MovimientoInventarioValorizado.where(
            origen_type: 'CabeceraConduce', origen_id: despacho&.cabecera_conduce_id,
            origen_detalle_type: 'DetalleConduce', origen_detalle_id: despacho&.id,
            articulo_id: detalle.articulo_id, tipo: 'venta', direccion: 'salida', reversa_de_id: nil
          ).order(:id).lock.to_a
          unless salida.one?
            raise Inventario::Idempotency::Conflict, 'El despacho asignado no conserva una salida WAC única para revertir.'
          end
          wac = linked.select { |movement| movement.movimiento_venta_origen_id == salida.first.id }
          unless wac.one? && wac.first.cantidad_base.to_d == asignacion.cantidad_base.to_d && wac.first.articulo_id == detalle.articulo_id
            raise Inventario::Idempotency::Conflict, 'La nota no conserva un movimiento WAC exacto para cada despacho asignado; requiere revisión manual.'
          end
          unless asignacion.valor_wac_devuelto.to_d == wac.first.valor_funcional.to_d
            raise Inventario::Idempotency::Conflict, 'El movimiento WAC difiere del snapshot inmutable de la asignación.'
          end
          [detalle, wac.first]
        end
        unless pares.length == asignaciones.length && linked.length == asignaciones.length && pares.map { |(_, movement)| movement.id }.uniq.length == linked.length
          raise Inventario::Idempotency::Conflict, 'Los movimientos WAC no coinciden de forma exacta con las asignaciones de despacho.'
        end
        pares
      else
        unless linked.one? && linked.first.movimiento_venta_origen_id.present? &&
               linked.first.cantidad_base.to_d == detalle.cantidad_en_unidades.to_d &&
               linked.first.articulo_id == detalle.articulo_id &&
               fisico.first.cantidad_en_unidades.to_d == linked.first.cantidad_base.to_d &&
               OperadoresMovimiento.return_operador(fisico.first.accion) == '+'
          raise Inventario::Idempotency::Conflict, 'La nota no conserva un movimiento WAC único que coincida con su devolución física; requiere revisión manual.'
        end
        [[detalle, linked.first]]
      end
    end
  end

  def self.validate_nota_cancellation_balances!(nota, cliente, aplicaciones, facturas_por_id)
    debit_note = nota.tipo_factura_id.to_i == TiposNotasId.debito
    return true unless debit_note

    if cliente && (cliente.balance || 0).to_d < nota.total.to_d.abs
      raise Inventario::Idempotency::Conflict, 'No se puede anular la nota débito porque pagos posteriores dejarían el balance del cliente negativo.'
    end

    aplicaciones.each do |aplicacion|
      factura = facturas_por_id.fetch(aplicacion.cabecera_factura_id)
      next if factura.is_contado && !(factura.is_viaje && !factura.pagada)

      if (factura.balance || 0).to_d < aplicacion.total.to_d.abs
        raise Inventario::Idempotency::Conflict, 'No se puede anular la nota débito porque pagos posteriores dejarían negativo el balance de una factura aplicada.'
      end
    end
    true
  end

  def self.recalcular_estado_factura_tras_anulacion!(factura)
    if factura.tipo.to_s.downcase == 'venta'
      total_creditos = factura.get_total_modificado_por_notas(TiposNotas.credito).to_d
      factura.estado = total_creditos < factura.total_factura.to_d
      return
    end

    dias_desde_emision = (DateTime.now - Date.parse(factura.fecha_equivalente.to_s)).to_i
    total_en_favor = factura.total_factura.to_d + factura.get_total_modificado_por_notas(TiposNotas.debito).to_d
    total_en_favor -= factura.itbis.to_d if dias_desde_emision >= 30
    total_en_contra = factura.get_total_modificado_por_notas(TiposNotas.credito).to_d
    factura.estado = (total_en_favor - total_en_contra) >= 1
  end

  def self.replay_nota_cancellation_request(request)
    payload = request.response_payload
    if payload['state'] == 'succeeded'
      return Response.new(nil, payload['status'] || HTTP_STATUS_CODE[:ok], payload['data'], payload['msg'] || [])
    end

    response = Response.new
    response.add_msg('La solicitud de anulación existe, pero no tiene un resultado confirmado. Consulte el estado antes de volver a intentar.')
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  private_class_method :validate_nota_cancellation_scope!, :lock_note_source_movements!, :validate_nota_cancellation_balances!,
    :recalcular_estado_factura_tras_anulacion!, :replay_nota_cancellation_request, :validate_shortfall_cancellation_coverage!,
    :validate_shortfall_invoices_unpaid!, :lock_note_source_valued_movements!

  # =========================================================================================================================================================

  def self.filtrarNota(params, paginate_params)
    res         = Response.new(params)
    arg         = params[:arg]
    tipo_nota   = params[:tipo_nota] || nil

    query       = "lower(notas.numero_comprobante || ' ' || notas.fecha_equivalente || ' ' || notas.total || ' ' || coalesce(notas.no_cliente_nombre,'') || ' ' || coalesce(notas.no_cliente_direccion,'') || ' ' || coalesce(clientes.nombre, '') || ' ' || coalesce(clientes.apellido, '')) LIKE lower(?)"
    query_params = ["%#{Nota.sanitize_sql_like(arg.to_s.strip)}%"]

    if tipo_nota.present?
      referencias = tipo_nota.split(',').map(&:strip)
      query += " AND tipo_facturas.referencia IN (?)"
      query_params << referencias

      notas = Nota
        .joins('left join clientes on clientes.id = notas.cliente_id inner join tipo_facturas on tipo_facturas.id = notas.tipo_factura_id')
        .where(query, *query_params)
        .order('notas.id DESC')
    else
      notas = Nota
        .joins('left join clientes on clientes.id = notas.cliente_id inner join tipo_facturas on tipo_facturas.id = notas.tipo_factura_id')
        .where(query, *query_params)
        .order('notas.id DESC')
    end

    if notas.exists?
      res.set_data(notas, { all: true }, Nota.models_includes)
    else
      res.set_data([])
      cantidad_registros = Nota.count
      res.add_msg(cantidad_registros == 0 ? "No existen notas registradas." : 'No existen notas con las especificaciones introducidas')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

  # =====================================================================================================================
  def ncf_modificado
    if (referencia = document_reference_as_referenced)
      origen = referencia.document_origin
      return origen.is_a?(CabeceraFactura) ? Contabilidad::ReemplazoFiscalElectronico.ncf_vigente(origen) : origen.numero_comprobante
    end
    facturas = facturas_aplicadas.includes(:cabecera_factura).map(&:cabecera_factura).compact
    return unless facturas.one? && ReemplazoFiscalElectronico.exists?(factura_origen_id: facturas.first.id, estado: 'aplicado')

    Contabilidad::ReemplazoFiscalElectronico.ncf_vigente(facturas.first)
  end
  # =====================================================================================================================

end
