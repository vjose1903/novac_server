require 'digest'

class DgiiSendWorker
  BATCH_SLEEP = 0.25.seconds
  LEASE_RECOVERY_INTERVAL = 30.seconds
  LEASE_SECONDS = 150
  RETRY_INTERVAL = 5.minutes
  MAX_PREPARE_ATTEMPTS = 8
  MAX_TRANSMIT_ATTEMPTS = 200
  MAX_RFCE_RECONCILIATION_ATTEMPTS = 200

  def self.run_forever
    @stopping = false
    archiver = Thread.new do
      until @stopping
        begin
          processed = Rails.application.executor.wrap do
            ActiveRecord::Base.connection_pool.with_connection do
              archived = process_drive_archive_one
              delivered = process_customer_delivery_one
              archived || delivered
            end
          end
          sleep(1) unless processed
        rescue StandardError => error
          Rails.logger.error({ event: 'dgii_archive_cycle_failed', code: error.class.name }.to_json)
          sleep(1)
        end
      end
    end
    until @stopping
      begin
        process_one || sleep(BATCH_SLEEP)
      rescue StandardError => error
        Rails.logger.error({ event: 'dgii_worker_cycle_failed', code: error.class.name }.to_json)
        sleep(BATCH_SLEEP)
      end
    end
  ensure
    @stopping = true
    archiver&.join(1)
  end

  def self.stop!
    @stopping = true
  end

  def self.process_one
    return false if DgiiWorkerControl.heartbeat_and_paused?

    recover_expired_leases_if_due!
    claimed = DgiiSendJob.claim_next!(lease_seconds: LEASE_SECONDS)
    return false unless claimed

    job, lease_token = claimed
    new(job, lease_token).process
    true
  end

  def self.recover_expired_leases_if_due!
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    return if @last_lease_recovery_at && now - @last_lease_recovery_at < LEASE_RECOVERY_INTERVAL

    DgiiSendJob.recover_expired_leases!
    DgiiSendJob.where(customer_delivery_status: 'started')
      .where('customer_delivery_started_at <= ?', 3.minutes.ago)
      .update_all(customer_delivery_status: 'unknown', updated_at: Time.current)
    @last_lease_recovery_at = now
  end

  def self.prepare_job_now(job_id)
    claimed = DgiiSendJob.claim_for_preparation!(job_id, lease_seconds: LEASE_SECONDS)
    return false unless claimed

    job, lease_token = claimed
    new(job, lease_token).prepare_only
  end

  def self.process_customer_delivery_one
    job = DgiiSendJob.where(status: %w[accepted accepted_conditional], customer_delivery_status: 'pending')
      .order(:id).first
    return false unless job

    new(job, nil).send(:dispatch_customer_delivery, job.document, {}, job.fiscal_status)
    true
  end

  def self.process_drive_archive_one
    recover_expired_drive_archives!
    job = DgiiSendJob.claim_next_drive_archive!
    return false unless job

    new(job, nil).archive_signed_xml
    true
  end

  def self.recover_expired_drive_archives!
    DgiiSendJob.where(drive_archive_status: 'processing')
      .where('drive_archive_next_attempt_at <= ?', Time.current)
      .update_all(drive_archive_status: 'failed', drive_archive_next_attempt_at: Time.current,
        drive_archive_last_error: 'El worker se interrumpió durante la carga; se reintentará.', updated_at: Time.current)
  end

  def initialize(job, lease_token)
    @job = job
    @lease_token = lease_token
  end

  def process
    @transmission_started = false
    document = @job.document
    unless document
      finish(status: 'needs_review', last_error_code: 'DOCUMENT_NOT_FOUND', last_error_message: 'No se encontró el documento asociado.')
      return
    end

    prepared = prepared_payload
    document.update_columns(dgii_send_status: 'sending')
    if @job.stage == 'reconcile'
      reconcile_track_id(document)
      return
    end
    unless prepared
      prepared = prepare_payload(document)
      return unless prepared
    end

    unless DgiiWorkerControl.transmission_allowed?
      finish(status: 'queued', stage: 'ready_to_transmit', next_attempt_at: DgiiWorkerControl.circuit_open_until,
        last_error_code: 'DGII_CIRCUIT_OPEN', last_error_message: 'La transmisión está pausada temporalmente por fallos de comunicación.')
      return
    end

    if %w[RFCE_NOT_FOUND TRACK_ID_NOT_FOUND MANUAL_RETRY_AFTER_DGII_NOT_FOUND MANUAL_RFCE_RETRY_AFTER_NOT_FOUND].include?(@job.last_error_code)
      @job.update!(stage: 'reconcile', reconciliation_attempts: @job.reconciliation_attempts + 1)
      return unless confirm_absence_before_transmission(document)
    end
    return finish(status: 'needs_review', stage: 'resolved', next_attempt_at: nil,
      last_error_code: 'TRANSMIT_LIMIT', last_error_message: 'Se agotaron los 200 intentos de envío.') if send_attempt_count >= MAX_TRANSMIT_ATTEMPTS

    renew_lease!
    @job.update!(stage: 'transmitting')
    @job.attempt_records.where(attempt_number: @job.attempts).update_all(
      stage: 'transmitting', transmission_started_at: Time.current, updated_at: Time.current
    )
    @transmission_started = true
    response = client(100).create_one(
      { document: @job.payload, prepared: prepared },
      after_path: 'transmit'
    )
    record_request_id(response)
    if successful?(response)
      DgiiWorkerControl.record_transmission_success!
    elsif response[:status].to_i >= 500
      DgiiWorkerControl.record_transmission_failure!
    end
    process_transmission_response(document, response)
  rescue Faraday::Error => error
    if @job.stage == 'reconcile' && rfce_document?
      retry_or_review_rfce(code: error.class.name)
    elsif @job.stage == 'reconcile'
      retry_or_review_reconciliation(data: { code: error.class.name })
    elsif @transmission_started
      DgiiWorkerControl.record_transmission_failure!
      # If the transmit endpoint was invoked, DGII may have received the POST.
      # Keep the signed XML and never turn this into an automatic second POST.
      commit_result(document, {}, { status: 'unknown', sequence_status: 'unknown',
        dgii_contingency: true, attempt_stage: 'transmitting', next_attempt_at: reconciliation_delay,
        last_error_code: error.class.name, last_error_message: safe_error_message(error) })
    else
      handle_prepare_failure(status: 502, data: { code: error.class.name })
    end
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_worker_error', job_id: @job.id, code: error.class.name }.to_json)
    return if @finished

    finish(status: 'needs_review', sequence_status: @transmission_started ? 'unknown' : @job.sequence_status, last_error_code: error.class.name,
      last_error_message: 'Error interno al procesar el envío DGII.')
  end

  def archive_signed_xml
    prepared = prepared_payload
    response = client(120).create_one(
      { document: @job.payload, prepared: prepared },
      after_path: 'archive'
    )
    data = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}
    if successful?(response) && data[:driveArchiveStatus] == 'uploaded'
      @job.update_columns(drive_archive_status: 'uploaded', drive_archive_completed_at: Time.current,
        drive_archive_next_attempt_at: nil, drive_archive_last_error: nil, updated_at: Time.current)
    else
      schedule_drive_archive_retry(data[:error].presence || response[:message].presence || 'Google Drive no confirmó el almacenamiento.')
    end
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_drive_archive_failed', job_id: @job.id, code: error.class.name }.to_json)
    schedule_drive_archive_retry('No se pudo conectar con el servicio de almacenamiento; se reintentará.')
  end

  def schedule_drive_archive_retry(message)
    delay_minutes = [2**[@job.drive_archive_attempts - 1, 0].max, 60].min
    @job.update_columns(drive_archive_status: 'failed',
      drive_archive_next_attempt_at: delay_minutes.minutes.from_now,
      drive_archive_last_error: message.to_s.truncate(1000), updated_at: Time.current)
  end

  def prepare_only
    document = @job.document
    prepared = prepare_payload(document)
    return false unless prepared

    finish(status: 'queued', stage: 'ready_to_transmit', next_attempt_at: Time.current,
      last_error_code: nil, last_error_message: nil)
    true
  rescue Faraday::Error => error
    handle_prepare_failure(status: 502, data: { code: error.class.name })
    false
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_prepare_error', job_id: @job.id, code: error.class.name }.to_json)
    finish(status: 'needs_review', stage: 'resolved', sequence_status: 'reserved',
      last_error_code: error.class.name, last_error_message: 'No se pudo generar y firmar el e-CF.')
    false
  end

  private

  def client(timeout)
    renew_lease! if @lease_token && !@finished
    BaseRequest::Client.new('novac-dgii', timeout: timeout, open_timeout: 15,
      custom_headers: @job.fiscal_context_headers)
  end

  def renew_lease!
    @job.with_active_lease!(@lease_token) do
      @job.update!(lease_expires_at: LEASE_SECONDS.seconds.from_now)
    end
  end

  def valid_track_records?(records)
    records.is_a?(Array) && records.all? { |item| item.is_a?(Hash) && (item['trackId'] || item[:trackId]).present? }
  end

  def confirm_absence_before_transmission(document)
    if rfce_document?
      response = client(75).create_one(rfce_status_parameters, after_path: 'summary-status')
      data = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}
      return true if successful?(response) && rfce_status_not_found?(data[:estado])
      unless successful?(response) && normalize_fiscal_status(data[:estado])
        retry_or_review_rfce(code: 'RFCE_PRE_SEND_CHECK_PENDING',
          message: 'No se confirmó la ausencia del resumen; el XML no se retransmitió.')
        return false
      end
      attrs = { status: normalize_fiscal_status(data[:estado]), fiscal_status: normalize_fiscal_status(data[:estado]),
        sequence_status: data[:secuenciaUtilizada] == false && normalize_fiscal_status(data[:estado]) == 'rejected' ? 'unused' : 'used',
        stage: 'resolved', next_attempt_at: nil, resolved_at: Time.current }.merge(drive_archive_attributes(data))
      commit_result(document, data, attrs)
    else
      response = client(75).get_all(after_path: 'reconcile', parameters: { encf: @job.encf })
      records = response[:data]
      unless successful?(response) && valid_track_records?(records)
        retry_or_review_reconciliation(data: { code: 'INVALID_PRE_SEND_CHECK' })
        return false
      end
      return true if records.empty?
      track_ids = records.map { |item| item['trackId'] || item[:trackId] }.uniq
      finish(status: track_ids.one? ? 'sent_pending_validation' : 'needs_review', stage: 'reconcile',
        sequence_status: 'used', track_id: track_ids.first, track_ids: track_ids,
        next_attempt_at: track_ids.one? ? Time.current : nil,
        last_error_code: track_ids.one? ? nil : 'DUPLICATE_TRACK_IDS',
        **drive_archive_attributes({}))
    end
    false
  end

  def prepared_payload
    xml = @job.signed_xml
    return if xml.blank?
    raise 'DGII_XML_HASH_MISMATCH' unless @job.signed_xml_sha256 == Digest::SHA256.hexdigest(xml)
    @job.prepared_payload.merge(
      'signedXml' => xml,
      'signedExtendedXml' => @job.signed_extended_xml
    )
  end

  def successful?(response)
    response[:status].to_i.between?(200, 299)
  end

  def record_request_id(response)
    request_id = response.dig(:data, 'request_id') || response.dig(:data, :request_id)
    return if request_id.blank?

    @job.attempt_records.where(attempt_number: @job.attempts).update_all(request_id: request_id, updated_at: Time.current)
  end

  def prepare_payload(document)
    prepared_response = client(90).create_one({ document: @job.payload }, after_path: 'prepare')
    unless successful?(prepared_response)
      handle_prepare_failure(prepared_response)
      return
    end

    prepared = prepared_response[:data] || {}
    signed_xml = prepared['signedXml'] || prepared[:signedXml]
    unless signed_xml.present?
      finish(status: 'needs_review', stage: 'resolved', sequence_status: 'reserved', last_error_code: 'MISSING_SIGNED_XML',
        last_error_message: 'El firmador no devolvió el e-CF firmado.')
      return
    end

    metadata = prepared.except('signedXml', :signedXml, 'signedExtendedXml', :signedExtendedXml)
    security_code = prepared['securityCode'] || prepared[:securityCode] ||
      prepared['security_code'] || prepared[:security_code] ||
      prepared.dig('qrData', 'codigoseguridad') || prepared.dig(:qrData, :codigoseguridad)
    qr_url = prepared['qr_url_dgii'] || prepared[:qr_url_dgii] || prepared['qrUrlDgii'] || prepared[:qrUrlDgii]
    unless qr_url.present? && security_code.present?
      finish(status: 'needs_review', stage: 'resolved', sequence_status: 'reserved',
        last_error_code: 'MISSING_QR_DATA',
        last_error_message: 'El firmador no devolvió la URL del QR y el código de seguridad; el e-CF no se transmitió.')
      return
    end

    @job.with_active_lease!(@lease_token) do
      @job.update!(prepared_payload: metadata, signed_xml: signed_xml,
        signed_extended_xml: prepared['signedExtendedXml'] || prepared[:signedExtendedXml],
        signed_xml_sha256: Digest::SHA256.hexdigest(signed_xml), stage: 'ready_to_transmit')
      document_updates = {
        dgii_send_status: 'queued', dgii_fiscal_status: nil,
        # Persist all signed representation data before the transmission starts.
        dgii_sequence_status: 'reserved', dgii_contingency: false,
        fecha_hora_firma: prepared['fechaHoraFirma'] || prepared[:fechaHoraFirma],
        qr_url_dgii: qr_url
      }
      document_updates[:security_code] = security_code if security_code.present?
      testecf_expiry = prepared['testEcfSequenceExpiry'] || prepared[:testEcfSequenceExpiry]
      if document.is_a?(CabeceraFactura) && testecf_expiry.present?
        document_updates[:fecha_valida] = Time.zone.strptime(testecf_expiry, '%d-%m-%Y')
      end
      document.update_columns(document_updates)
    end
    @job.prepared_payload.merge('signedXml' => signed_xml,
      'signedExtendedXml' => prepared['signedExtendedXml'] || prepared[:signedExtendedXml])
  end

  def handle_prepare_failure(response)
    status = response[:status].to_i
    code = response.dig(:data, 'code') || response.dig(:data, :code) || 'PREPARE_FAILED'
    if status >= 500 && @job.attempt_records.where(stage: 'preparing').count < MAX_PREPARE_ATTEMPTS
      finish(status: 'queued', stage: 'preparing', next_attempt_at: RETRY_INTERVAL.from_now,
        last_error_code: code, last_error_message: 'No se pudo contactar el servicio de firma.')
    else
      finish(status: 'needs_review', stage: 'resolved', next_attempt_at: nil,
        last_error_code: code, last_error_message: 'No se pudo generar y firmar el e-CF.')
    end
  end

  def process_transmission_response(document, response)
    data = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}
    if successful?(response)
      fiscal_status = normalize_fiscal_status(data[:estado])
      sequence_status = if sequence_used?(data)
        'used'
      elsif data[:secuenciaUtilizada] == false && fiscal_status == 'rejected'
        'unused'
      else
        fiscal_status.present? ? 'used' : 'unknown'
      end
      status = fiscal_status || (data[:trackId].present? ? 'sent_pending_validation' : 'unknown')

      return handle_rejected_note(document, data, sequence_status) if fiscal_status == 'rejected' && document.is_a?(Nota)

      attributes = {
        status: status,
        stage: %w[sent_pending_validation unknown].include?(status) ? 'reconcile' : 'resolved',
        fiscal_status: fiscal_status,
        sequence_status: sequence_status,
        track_id: data[:trackId],
        track_ids: data[:trackId].present? ? [data[:trackId]] : [],
        next_attempt_at: status == 'sent_pending_validation' ? Time.current : nil,
        last_error_code: nil,
        last_error_message: nil,
        resolved_at: fiscal_status.present? ? Time.current : nil
      }.merge(drive_archive_attributes(data))
      commit_result(document, data, attributes)
    else
      error_data = data
      if [401, 403, 409, 422].include?(response[:status].to_i) && error_data[:transmissionStatus] == 'not_started'
        finish(status: 'needs_review', stage: 'resolved', sequence_status: 'reserved', next_attempt_at: nil,
          last_error_code: error_data[:code].presence || 'DGII_AUTH_OR_VALIDATION_ERROR',
          last_error_message: response[:message].presence || 'Revise el ambiente, las credenciales o la validación del servicio.')
        return
      end
      if error_data[:transmissionStatus] == 'not_started'
        retryable = send_attempt_count < MAX_TRANSMIT_ATTEMPTS &&
          !%w[DGII_CONTEXT_MISMATCH DGII_AUTH_ERROR SIGNED_METADATA_INVALID].include?(error_data[:code].to_s)
        attrs = { status: retryable ? 'queued' : 'needs_review', stage: retryable ? 'ready_to_transmit' : 'resolved',
          sequence_status: 'reserved', next_attempt_at: retryable ? RETRY_INTERVAL.from_now : nil,
          last_error_code: error_data[:code] || 'DGII_TRANSMISSION_NOT_STARTED',
          last_error_message: transmission_failure_message(response, error_data, fallback: 'No se pudo iniciar la transmisión a DGII; el e-CF firmado queda en cola.') }
        attrs[:dgii_contingency] = transport_failure?(response, error_data) if retryable
        commit_result(document, error_data, attrs)
        return
      end
      if error_data[:trackId].present?
        attrs = { status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
          track_id: error_data[:trackId], track_ids: [error_data[:trackId]],
          attempt_stage: 'transmitting', next_attempt_at: Time.current,
          **drive_archive_attributes(error_data),
          last_error_code: error_data[:code] || 'DGII_STATUS_PENDING',
          last_error_message: 'DGII recibió el e-CF; se consultará el resultado fiscal.' }
        commit_result(document, error_data, attrs)
        return
      end
      attrs = { status: 'unknown', sequence_status: 'unknown', track_id: nil,
        attempt_stage: 'transmitting', next_attempt_at: reconciliation_delay,
        last_error_code: error_data[:code] || 'DGII_TRANSMISSION_UNKNOWN',
        last_error_message: transmission_failure_message(response, error_data, fallback: 'El resultado del envío requiere reconciliación.') }
      attrs[:dgii_contingency] = transport_failure?(response, error_data)
      commit_result(document, error_data, attrs)
    end
  end

  def reconcile_track_id(document)
    if @job.track_id.blank?
      if rfce_document?
        reconcile_rfce_status(document)
        return
      end

      encf = @job.payload['numero_comprobante'] || @job.payload[:numero_comprobante]
      response = client(75).get_all(after_path: 'reconcile', parameters: { encf: encf })
      unless successful?(response)
        retry_or_review_reconciliation(response)
        return
      end

      records = response[:data]
      unless valid_track_records?(records)
        retry_or_review_reconciliation(data: { code: 'INVALID_TRACK_RESPONSE' })
        return
      end
      track_ids = records.filter_map { |record| record['trackId'] || record[:trackId] }.uniq
      if track_ids.empty?
        queue_transmission_retry_after_not_found(
          code: 'TRACK_ID_NOT_FOUND',
          message: 'DGII aún no encuentra el e-CF. Se volverá a consultar antes de reenviar el mismo XML firmado.'
        )
        return
      end

      @job.with_active_lease!(@lease_token) { document.update_columns(trackId: track_ids.first, dgii_send_status: track_ids.one? ? 'sent_pending_validation' : 'needs_review', dgii_sequence_status: 'used') }
      if track_ids.many?
        @job.update!(track_id: track_ids.first, track_ids: track_ids)
        finish(status: 'needs_review', stage: 'resolved', sequence_status: 'used',
          track_id: track_ids.first, track_ids: track_ids, **drive_archive_attributes({}), last_error_code: 'DUPLICATE_TRACK_IDS',
          last_error_message: 'DGII reportó más de un TrackId para el mismo e-NCF; requiere revisión.')
      else
        finish(status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
          track_id: track_ids.first, track_ids: track_ids, **drive_archive_attributes({}), next_attempt_at: Time.current,
          last_error_code: nil, last_error_message: nil)
      end
      return
    end

    response = client(75).get_all(after_path: 'status', parameters: { trackId: @job.track_id })
    unless successful?(response)
      retry_or_review_reconciliation(response)
      return
    end

    data = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}
    fiscal_status = normalize_fiscal_status(data[:estado])
    if fiscal_status
      sequence_status = data[:secuenciaUtilizada] == false && fiscal_status == 'rejected' ? 'unused' : 'used'
      return handle_rejected_note(document, data, sequence_status) if fiscal_status == 'rejected' && document.is_a?(Nota)
      attrs = { status: fiscal_status, stage: 'resolved', fiscal_status: fiscal_status,
        sequence_status: sequence_status, track_ids: [@job.track_id], resolved_at: Time.current, next_attempt_at: nil,
        last_error_code: nil, last_error_message: nil }.merge(drive_archive_attributes(data))
      commit_result(document, data.merge(trackId: @job.track_id), attrs)
    elsif @job.reconciliation_attempts >= DgiiSendJob::MAX_RECONCILIATION_ATTEMPTS
      finish(status: 'needs_review', stage: 'resolved', sequence_status: 'used',
        next_attempt_at: nil, last_error_code: 'TRACK_STATUS_POLL_LIMIT',
        last_error_message: 'Se agotó el límite de consultas del resultado DGII.')
    else
      finish(status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
        next_attempt_at: initial_result_poll_at)
    end
  end

  def reconcile_rfce_status(document)
    response = client(75).create_one(rfce_status_parameters, after_path: 'summary-status')
    unless successful?(response)
      retry_or_review_rfce(
        code: response.dig(:data, 'code') || 'RFCE_STATUS_QUERY_FAILED',
        message: response[:message]
      )
      return
    end

    data = (response[:data] || {}).with_indifferent_access
    fiscal_status = normalize_fiscal_status(data[:estado])
    if fiscal_status
      sequence_status = data[:secuenciaUtilizada] == false && fiscal_status == 'rejected' ? 'unused' : 'used'
      attributes = {
        status: fiscal_status, stage: 'resolved', fiscal_status: fiscal_status,
        sequence_status: sequence_status, next_attempt_at: nil,
        resolved_at: Time.current, last_error_code: nil, last_error_message: nil
      }.merge(drive_archive_attributes(data))
      commit_result(document, data, attributes)
    elsif rfce_status_in_process?(data[:estado])
      retry_or_review_rfce(code: 'RFCE_IN_PROCESS',
        message: 'DGII respondió que el resumen sigue en proceso; se consultará nuevamente antes de cualquier reenvío.')
    elsif rfce_status_not_found?(data[:estado])
      queue_transmission_retry_after_not_found(
        code: 'RFCE_NOT_FOUND',
        message: 'DGII no encontró el resumen. Se reintentará el mismo XML firmado después de confirmar nuevamente que no fue recibido.'
      )
    else
      retry_or_review_rfce(code: 'RFCE_STATUS_UNKNOWN',
        message: 'DGII devolvió un estado RFCE no reconocido; se consultará nuevamente antes de cualquier reenvío.')
    end
  end

  def retry_or_review_rfce(code:, message: nil)
    if @job.reconciliation_attempts >= MAX_RFCE_RECONCILIATION_ATTEMPTS
      finish(status: 'needs_review', stage: 'resolved', sequence_status: 'unknown',
        next_attempt_at: nil, last_error_code: code,
        last_error_message: message.presence || 'No se pudo confirmar el estado RFCE después de varias consultas; requiere revisión.')
    else
      finish(status: 'unknown', stage: 'reconcile', sequence_status: 'unknown',
        next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: code,
        last_error_message: message.presence || 'Falló la consulta técnica del estado del resumen; se hará un reintento limitado.')
    end
  end

  def queue_transmission_retry_after_not_found(code:, message:)
    if send_attempt_count >= MAX_TRANSMIT_ATTEMPTS
      finish(status: 'needs_review', stage: 'resolved', sequence_status: 'reserved',
        attempt_stage: 'reconcile', next_attempt_at: nil, last_error_code: code,
        last_error_message: "Se agotaron los #{MAX_TRANSMIT_ATTEMPTS} envíos automáticos; DGII aún no encuentra el comprobante. #{message}")
      return
    end

    finish(status: 'queued', stage: 'ready_to_transmit', sequence_status: 'reserved',
      attempt_stage: 'reconcile', track_id: nil, track_ids: [], reconciliation_attempts: 0,
      next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: code,
      last_error_message: "#{message} Próximo intento en 5 minutos (intento #{send_attempt_count}/#{MAX_TRANSMIT_ATTEMPTS}).")
  end

  def send_attempt_count
    @job.attempt_records.where.not(transmission_started_at: nil).count
  end

  def rfce_document?
    @job.document_type == 'CabeceraFactura' &&
      (@job.payload['TipoeCF'] || @job.payload[:TipoeCF]).to_s == '32' &&
      (@job.payload['total_factura'] || @job.payload[:total_factura]).to_d < 250_000
  end

  def rfce_status_parameters
    metadata = (@job.prepared_payload || {}).with_indifferent_access
    qr_data = (metadata[:qrData] || {}).with_indifferent_access
    buyer = @job.payload['NoCliente_rnc'] || @job.payload[:NoCliente_rnc] ||
      @job.payload.dig('cliente', 'rnc') || @job.payload.dig(:cliente, :rnc)
    buyer = nil if buyer.to_s.strip.in?(%w[---------- N/A NULL])
    {
      encf: qr_data[:encf].presence || @job.encf,
      rncemisor: qr_data[:rncemisor],
      securityCode: qr_data[:codigoseguridad].presence || metadata[:securityCode] || @job.document&.security_code,
      rncComprador: buyer.presence
    }.compact_blank
  end

  def rfce_status_not_found?(value)
    normalized = value.to_s.strip.downcase
    normalized.include?('no encontrado') || normalized.include?('no fue encontrado') ||
      normalized.include?('no fue encontrada') || normalized == 'not found'
  end

  def rfce_status_in_process?(value)
    %w[en proceso in process processing].include?(value.to_s.strip.downcase)
  end

  def handle_rejected_note(document, data, sequence_status)
    @job.with_active_lease!(@lease_token) do
      reversal = document.revert_movimientos_facturas
      if reversal.status_valid
        attrs = { status: 'rejected', stage: 'resolved', fiscal_status: 'rejected',
          sequence_status: sequence_status, track_id: data[:trackId] || @job.track_id,
          resolved_at: Time.current, next_attempt_at: nil, last_error_code: nil, last_error_message: nil }
        attrs.merge!(drive_archive_attributes(data))
        persist_document_result(document, data, attrs)
        finish(attrs)
      else
        message = 'DGII rechazó la nota y no se pudo revertir el balance asociado.'
        attrs = { status: 'needs_review', stage: 'resolved', fiscal_status: 'rejected',
          sequence_status: sequence_status, track_id: data[:trackId] || @job.track_id,
          last_error_code: 'NOTE_BALANCE_REVERSAL_FAILED', last_error_message: message }
        attrs.merge!(drive_archive_attributes(data))
        persist_document_result(document, data, attrs)
        finish(attrs)
      end
    end
    true
  end

  def retry_or_review_reconciliation(response)
    if @job.reconciliation_attempts >= DgiiSendJob::MAX_RECONCILIATION_ATTEMPTS
      sequence_status = @job.track_id.present? ? 'used' : 'unknown'
      finish(status: 'needs_review', stage: 'resolved', sequence_status: sequence_status,
        next_attempt_at: nil, last_error_code: 'TRACK_STATUS_POLL_LIMIT',
        last_error_message: 'No se pudo consultar el estado final dentro del límite configurado.')
    else
      status = @job.track_id.present? ? 'sent_pending_validation' : 'unknown'
      sequence_status = @job.track_id.present? ? 'used' : 'unknown'
      finish(status: status, stage: 'reconcile', sequence_status: sequence_status,
        next_attempt_at: RETRY_INTERVAL.from_now,
        last_error_code: response.dig(:data, 'code') || 'TRACK_STATUS_QUERY_FAILED',
        last_error_message: 'La consulta del resultado DGII se reintentará.')
    end
  end

  def normalize_fiscal_status(value)
    case value.to_s.downcase
    when 'aceptado', 'accepted' then 'accepted'
    when 'aceptado condicional', 'accepted conditional', 'accepted_conditional' then 'accepted_conditional'
    when 'rechazado', 'rejected' then 'rejected'
    end
  end

  def drive_archive_attributes(data)
    if data[:driveArchiveStatus].to_s == 'uploaded'
      { drive_archive_status: 'uploaded', drive_archive_completed_at: Time.current,
        drive_archive_next_attempt_at: nil, drive_archive_last_error: nil }
    else
      { drive_archive_status: 'pending', drive_archive_next_attempt_at: Time.current,
        drive_archive_last_error: data[:driveArchiveError].presence }
    end
  end

  def sequence_used?(data)
    return true if data[:secuenciaUtilizada] == true

    Array(data[:mensajes]).any? do |message|
      (message['codigo'] || message[:codigo]).to_s == '75'
    end
  end

  def commit_result(document, data, attributes)
    @job.with_active_lease!(@lease_token) do
      persist_document_result(document, data, attributes)
      finish(attributes)
    end
  end

  def persist_document_result(document, data, attributes)
    fiscal_status = attributes[:fiscal_status]
    signed_metadata = (@job.prepared_payload || {}).with_indifferent_access
    legacy_fiscal_label = { 'accepted' => 'Aceptado', 'accepted_conditional' => 'Aceptado Condicional', 'rejected' => 'Rechazado' }[fiscal_status]
    updates = {
      dgii_send_status: attributes[:status],
      dgii_fiscal_status: fiscal_status,
      dgii_sequence_status: attributes[:sequence_status],
      dgii_contingency: if attributes.key?(:dgii_contingency)
        attributes[:dgii_contingency]
      else
        fiscal_status.present? ? false : document.dgii_contingency
      end,
      trackId: data[:trackId].presence || @job.track_id,
      fecha_hora_firma: signed_metadata[:fechaHoraFirma].presence || document.fecha_hora_firma || data[:fecha_hora_firma],
      security_code: signed_metadata[:securityCode].presence || document.security_code || data[:security_code],
      xml_file_name: signed_metadata[:fileName].presence || document.xml_file_name || data[:xml_file_name],
      qr_url_dgii: signed_metadata[:qr_url_dgii].presence || document.qr_url_dgii || data[:qr_url_dgii],
      dgii_message: data[:message].presence || document.dgii_message
    }
    updates[:is_aceptada] = legacy_fiscal_label if legacy_fiscal_label
    updates[:estado] = false if fiscal_status == 'rejected'
    @job.with_active_lease!(@lease_token) { document.update_columns(updates) }
    if fiscal_status == 'rejected'
      @job.update_columns(customer_delivery_status: 'not_applicable',
        customer_delivery_completed_at: Time.current, updated_at: Time.current)
    end
  end

  def dispatch_customer_delivery(document, result, fiscal_status)
    return unless %w[accepted accepted_conditional].include?(fiscal_status)
    return unless @job.customer_delivery_status == 'pending'

    claimed = false
    @job.with_lock do
      if @job.customer_delivery_status == 'pending'
        @job.update!(customer_delivery_status: 'started', customer_delivery_started_at: Time.current)
        claimed = true
      end
    end
    return unless claimed

    response = client(90).create_one(
      { document: @job.payload, prepared: prepared_payload, result: result },
      after_path: 'finalize'
    )
    data = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}
    if successful?(response)
      status = data[:deliveryStatus].presence || 'completed'
      @job.update_columns(customer_delivery_status: status, customer_delivery_completed_at: Time.current, updated_at: Time.current)
    else
      @job.update_columns(customer_delivery_status: 'unknown', updated_at: Time.current)
    end
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_customer_delivery_error', job_id: @job.id, code: error.class.name }.to_json)
    # Do not repeat a possibly completed external delivery automatically.
    @job.update_columns(customer_delivery_status: 'unknown', updated_at: Time.current)
  end

  def finish(attributes)
    attributes = attributes.symbolize_keys
    attributes.delete(:lease_token)
    updated = @job.finish!(attributes.merge(lease_token: @lease_token))
    @finished = true if updated
    if updated && (document = @job.document)
      updates = { dgii_send_status: attributes[:status] }
      updates[:dgii_fiscal_status] = attributes[:fiscal_status] if attributes.key?(:fiscal_status)
      updates[:dgii_sequence_status] = attributes[:sequence_status] if attributes.key?(:sequence_status)
      document.update_columns(updates)
    end
    updated
  end

  def safe_error_message(error)
    error.message.to_s.gsub(/https?:\/\/\S+/, '[endpoint]').first(500)
  end

  def transmission_failure_message(response, error_data, fallback:)
    message = response[:message].presence || fallback
    diagnostics = (error_data[:diagnostics] || {}).with_indifferent_access
    return message unless diagnostics.present?

    details = []
    if diagnostics[:upstream_status].present?
      details << "DGII HTTP #{diagnostics[:upstream_status]} #{diagnostics[:upstream_status_text]}".strip
    end
    details << "endpoint #{diagnostics[:upstream_method]} #{diagnostics[:upstream_endpoint]}".strip if diagnostics[:upstream_endpoint].present?
    if diagnostics[:response_body_empty]
      details << 'DGII no devolvió cuerpo de error'
    elsif diagnostics[:response_body_bytes].present?
      details << "cuerpo de respuesta de #{diagnostics[:response_body_bytes]} bytes"
    end

    response_headers = (diagnostics[:response_headers] || {}).with_indifferent_access
    %i[x_request_id x_correlation_id traceparent retry_after].each do |header|
      value = response_headers[header] || response_headers[header.to_s.tr('_', '-')]
      details << "#{header.to_s.tr('_', '-')}: #{value}" if value.present?
    end
    details << "Content-Type enviado: #{diagnostics[:request_content_type]}" if diagnostics[:request_content_type].present?
    details << "Content-Length enviado: #{diagnostics[:request_content_length]}" if diagnostics[:request_content_length].present?

    ([message] + details).compact.uniq.join(' | ').truncate(1500)
  end

  def transport_failure?(response, data)
    code = data[:code].to_s
    upstream = (data[:diagnostics] || {}).with_indifferent_access[:upstream_status].to_i
    upstream >= 500 || %w[ECONNRESET ETIMEDOUT ECONNABORTED ENOTFOUND EAI_AGAIN ECONNREFUSED HPE_INVALID_CONSTANT].include?(code)
  end

  def initial_result_poll_at
    @job.created_at > 15.seconds.ago ? 0.2.seconds.from_now : RETRY_INTERVAL.from_now
  end

  def reconciliation_delay
    Time.current
  end
end
