require 'digest'

class DgiiSendWorker
  BATCH_SLEEP = 0.25.seconds
  LEASE_RECOVERY_INTERVAL = 30.seconds
  LEASE_SECONDS = 150
  RETRY_INTERVAL = 5.minutes
  DIRECT_SEND_ATTEMPTS = 3
  DIRECT_VALIDATION_ATTEMPTS = 15
  DIRECT_VALIDATION_SECONDS = 30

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
    reconcile_credit_notes_if_due!
    claimed = DgiiSendJob.claim_next!(lease_seconds: LEASE_SECONDS)
    return false unless claimed

    job, lease_token = claimed
    new(job, lease_token).process
    sync_contingency_mode
    true
  end

  def self.reconcile_credit_notes_if_due!
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    return if @last_credit_note_reconciliation_at && now - @last_credit_note_reconciliation_at < LEASE_RECOVERY_INTERVAL

    Contabilidad::ReservaNotaCreditoVentaFx.reconciliar_pendientes!
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar_pendientes!
    Contabilidad::ReconocimientoVentaElectronica.reconciliar_pendientes!
    Contabilidad::ReemplazoFiscalElectronico.reconciliar_pendientes!
    @last_credit_note_reconciliation_at = now
  end

  def self.process_direct_initial_job!(job_id)
    job = DgiiSendJob.find_by(id: job_id)
    return { status: 'queued' } unless job&.status == 'sending' && job.stage == 'direct_preparing'

    new(job, job.lease_token).send(:send_direct_initial).tap do
      sync_contingency_mode
    end
  end

  def self.prepare_contingency_initial_job!(job_id)
    job = DgiiSendJob.find_by(id: job_id)
    return { status: 'queued' } unless job&.status == 'sending' && job.stage == 'preparing'

    new(job, job.lease_token).send(:prepare_contingency_initial).tap do
      sync_contingency_mode
    end
  end

  def self.sync_contingency_mode
    DgiiWorkerControl.sync_contingency_mode_with_queue!
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_contingency_sync_failed', code: error.class.name }.to_json)
  end
  private_class_method :sync_contingency_mode

  def self.recover_expired_leases_if_due!
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    return if @last_lease_recovery_at && now - @last_lease_recovery_at < LEASE_RECOVERY_INTERVAL

    DgiiSendJob.recover_expired_leases!
    DgiiSendJob.where(customer_delivery_status: 'started')
      .where('customer_delivery_started_at <= ?', 3.minutes.ago)
      .update_all(customer_delivery_status: 'unknown', updated_at: Time.current)
    @last_lease_recovery_at = now
  end

  def self.process_customer_delivery_one
    job = DgiiSendJob.where(status: %w[accepted accepted_conditional], customer_delivery_status: 'pending')
      .where("NOT EXISTS (SELECT 1 FROM reemplazos_fiscales_electronicos r WHERE " \
        "dgii_send_jobs.document_type = 'CabeceraFactura' AND r.factura_fiscal_id = dgii_send_jobs.document_id AND r.estado <> 'aplicado')")
      .where("NOT EXISTS (SELECT 1 FROM reconocimientos_ventas_electronicas r WHERE " \
        "dgii_send_jobs.document_type = 'CabeceraFactura' AND r.cabecera_factura_id = dgii_send_jobs.document_id AND r.estado <> 'aplicado')")
      .where("NOT EXISTS (SELECT 1 FROM reservas_notas_credito_electronicas_locales r WHERE " \
        "dgii_send_jobs.document_type = 'Nota' AND r.nota_id = dgii_send_jobs.document_id AND r.estado <> 'aplicado')")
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
      finish(status: 'queued', stage: 'preparing', next_attempt_at: RETRY_INTERVAL.from_now,
        last_error_code: 'DOCUMENT_NOT_FOUND', last_error_message: 'No se encontró el documento asociado; se reintentará en 5 minutos.')
      return
    end

    @job.with_active_lease!(@lease_token) { document.update_columns(dgii_send_status: 'sending') }
    if @job.stage == 'reconcile'
      reconcile_track_id(document)
      return
    end
    prepared = prepared_payload
    unless prepared
      prepared = prepare_payload(document)
      return unless prepared
    end

    status_snapshot = DgiiServiceStatusPoller.refresh_snapshot
    if status_snapshot&.[](:status) == 'degraded' && known_dgii_incident_for_document_environment?(status_snapshot)
      defer_for_known_dgii_incident(document)
      return
    end

    if %w[RFCE_NOT_FOUND TRACK_ID_NOT_FOUND MANUAL_RETRY_AFTER_DGII_NOT_FOUND MANUAL_RFCE_RETRY_AFTER_NOT_FOUND].include?(@job.last_error_code)
      @job.with_active_lease!(@lease_token) do
        @job.update!(stage: 'reconcile', reconciliation_attempts: @job.reconciliation_attempts + 1)
      end
      return unless confirm_absence_before_transmission(document)
    end
    return if detener_retransmision_nota_fx!

    mark_transmission_started!
    response = client(100).create_one(
      { document: @job.payload, prepared: prepared },
      after_path: 'transmit'
    )
    record_request_id(response)
    process_transmission_response(document, response)
  rescue Faraday::Error => error
    if @job.stage == 'reconcile' && @job.rfce?
      retry_or_review_rfce(code: error.class.name)
    elsif @job.stage == 'reconcile'
      retry_or_review_reconciliation(data: { code: error.class.name })
    elsif @transmission_started
      # If the transmit endpoint was invoked, DGII may have received the POST.
      # Keep the signed XML and never turn this into an automatic second POST.
      commit_result(document, {}, { status: 'unknown', sequence_status: 'unknown',
        attempt_stage: 'transmitting', next_attempt_at: RETRY_INTERVAL.from_now,
        last_error_code: error.class.name, last_error_message: safe_error_message(error) })
    else
      defer_preparation_failure(error.class.name, safe_error_message(error))
    end
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_worker_error', job_id: @job.id, code: error.class.name }.to_json)
    return if @finished

    uncertain = @transmission_started || @job.stage == 'reconcile'
    finish(status: uncertain ? 'unknown' : 'queued',
      stage: uncertain ? 'reconcile' : 'preparing',
      sequence_status: @transmission_started ? 'unknown' : @job.sequence_status,
      next_attempt_at: RETRY_INTERVAL.from_now,
      last_error_code: error.class.name, last_error_message: 'Error interno al procesar el envío DGII; se reintentará en 5 minutos.')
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
    delay_minutes = [2**(@job.drive_archive_attempts - 1).clamp(0, 6), 60].min
    @job.update_columns(drive_archive_status: 'failed',
      drive_archive_next_attempt_at: delay_minutes.minutes.from_now,
      drive_archive_last_error: message.to_s.truncate(1000), updated_at: Time.current)
  end

  private

  def send_direct_initial
    @transmission_started = false
    document = @job.document
    unless document
      finish(status: 'queued', stage: 'preparing', next_attempt_at: RETRY_INTERVAL.from_now,
        last_error_code: 'DOCUMENT_NOT_FOUND', last_error_message: 'No se encontró el documento asociado.')
      return { status: 'queued' }
    end

    prepared = nil
    loop do
      prepared ||= prepare_payload(document) do |code, message|
        if @job.attempts < DIRECT_SEND_ATTEMPTS
          start_next_direct_attempt!(code, message, stage: 'direct_preparing')
        else
          defer_preparation_failure(code, message, contingency: true)
        end
      end
      break if @finished
      next unless prepared
      return { status: @job.status, message: @job.last_error_message } if detener_retransmision_nota_fx!

      mark_transmission_started!(stage: 'direct_transmitting')
      response = client(100).create_one({ document: @job.payload, prepared: prepared }, after_path: 'transmit')
      record_request_id(response)
      data = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}
      fiscal_status = normalize_fiscal_status(data[:estado])

      if !nota_fx_reservada? && !nota_local_contable? && !venta_electronica_contable? && !successful?(response) && data[:transmissionStatus] == 'not_started' &&
          data[:trackId].blank? && !sequence_used?(data) && !fiscal_status && @job.attempts < DIRECT_SEND_ATTEMPTS
        @transmission_started = false
        start_next_direct_attempt!(data[:code], response[:message], stage: 'ready_to_transmit')
        next
      end

      if !fiscal_status && (data[:trackId].present? || (@job.rfce? && successful?(response)))
        response = wait_for_direct_validation(response, data)
      end
      process_transmission_response(document, response, direct: true)
      break
    end
    { status: @job.status, message: @job.last_error_message }
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_direct_submission_error', job_id: @job.id, code: error.class.name }.to_json)
    unless @finished
      finish(status: @job.track_id.present? ? 'sent_pending_validation' : (@transmission_started ? 'unknown' : 'queued'),
        stage: @transmission_started ? 'reconcile' : 'preparing',
        sequence_status: @job.track_id.present? ? 'used' : (@transmission_started ? 'unknown' : 'reserved'),
        next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: error.class.name,
        last_error_message: 'El envío directo continuará automáticamente en la cola.')
    end
    { status: @job.status, message: @job.last_error_message }
  end

  def prepare_contingency_initial
    @transmission_started = false
    document = @job.document
    unless document
      defer_preparation_failure('DOCUMENT_NOT_FOUND', 'No se encontró el documento asociado; se reintentará en 5 minutos.', contingency: true)
      return { status: @job.status }
    end

    @job.with_active_lease!(@lease_token) { document.update_columns(dgii_send_status: 'sending') }
    prepared = prepare_payload(document) do |code, message|
      defer_preparation_failure(code, message, contingency: true)
    end
    return { status: @job.status } unless prepared

    finish(status: 'queued', stage: 'ready_to_transmit', sequence_status: 'reserved',
      next_attempt_at: Time.current, attempt_stage: 'preparing')
    { status: @job.status }
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_contingency_preparation_error', job_id: @job.id, code: error.class.name }.to_json)
    defer_preparation_failure(error.class.name,
      'No se pudo preparar el e-CF para la contingencia; se reintentará en 5 minutos.', contingency: true) unless @finished
    { status: @job.status }
  end

  def wait_for_direct_validation(response, data)
    track_id = data[:trackId]
    if track_id.present?
      # Recovery must keep querying this receipt even if the request is interrupted.
      @job.with_active_lease!(@lease_token) do
        @job.update!(track_id: track_id, track_ids: [track_id], sequence_status: 'used')
      end
    end

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DIRECT_VALIDATION_SECONDS
    delay = 0.2
    DIRECT_VALIDATION_ATTEMPTS.times do |attempt|
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      break if remaining <= 0

      if attempt.positive?
        break if delay >= remaining
        sleep(delay)
        delay = [delay * 2, 2].min
      end
      timeout = [deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 5].min
      break if timeout <= 0

      begin
        result = if track_id.present?
          client(timeout).get_all(after_path: 'status', parameters: { trackId: track_id })
        else
          client(timeout).create_one(rfce_status_parameters, after_path: 'summary-status')
        end
      rescue Faraday::Error
        next
      end

      status_data = result[:data].is_a?(Hash) ? result[:data].with_indifferent_access : {}
      next unless successful?(result) && normalize_fiscal_status(status_data[:estado])

      result_data = data.merge(status_data)
      result_data[:trackId] = track_id if track_id.present?
      return response.merge(status: result[:status], data: result_data, message: fiscal_message(status_data))
    end
    response
  end

  def mark_transmission_started!(stage: 'transmitting')
    @job.with_active_lease!(@lease_token) do
      now = Time.current
      @job.update!(stage: stage, lease_expires_at: LEASE_SECONDS.seconds.from_now)
      @job.attempt_records.where(attempt_number: @job.attempts).update_all(
        stage: 'transmitting', transmission_started_at: now, updated_at: now
      )
    end
    @transmission_started = true
  end

  def nota_fx_reservada?
    @job.document_type == 'Nota' && Contabilidad::ReservaNotaCreditoVentaFx.nota_fx?(@job.document)
  end

  def venta_electronica_contable?
    @job.document_type == 'CabeceraFactura' && ReconocimientoVentaElectronica.exists?(cabecera_factura_id: @job.document_id)
  end

  def reemplazo_fiscal_contable?
    @job.document_type == 'CabeceraFactura' && ReemplazoFiscalElectronico.exists?(factura_fiscal_id: @job.document_id)
  end

  def nota_local_contable?
    @job.document_type == 'Nota' && ReservaNotaCreditoElectronicaLocal.exists?(nota_id: @job.document_id)
  end

  def detener_retransmision_nota_fx!
    if (venta_electronica_contable? || reemplazo_fiscal_contable?) && @job.attempt_records.where.not(transmission_started_at: nil).exists?
      finish(status: 'unknown', stage: 'reconcile', sequence_status: 'unknown',
        next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: 'ACCOUNTING_RETRANSMISSION_BLOCKED',
        last_error_message: 'La venta ya tiene un intento de transmisión. Se consultará su estado sin reenviarla.')
      return true
    end
    return false unless (nota_fx_reservada? || nota_local_contable?) && @job.attempt_records.where.not(transmission_started_at: nil).exists?

    finish(status: 'unknown', stage: 'reconcile', sequence_status: 'unknown',
      next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: 'FX_RETRANSMISSION_BLOCKED',
      last_error_message: 'La nota FX ya tiene un intento de transmisión. Se consultará su estado sin reenviarla.')
    true
  end

  def start_next_direct_attempt!(code, message, stage:)
    @job.with_active_lease!(@lease_token) do
      now = Time.current
      @job.attempt_records.where(attempt_number: @job.attempts, status: 'in_progress').update_all(
        status: 'retrying', error_code: code, error_message: message.to_s.truncate(1000),
        finished_at: now, updated_at: now
      )
      @job.update!(attempts: @job.attempts + 1, last_attempt_at: now, stage: 'direct_preparing')
      @job.attempt_records.create!(attempt_number: @job.attempts, stage: stage,
        status: 'in_progress', started_at: now)
    end
  end

  def client(timeout)
    renew_lease! if @lease_token && !@finished
    BaseRequest::Client.new('novac-dgii', timeout: timeout, open_timeout: [timeout, 15].min,
      custom_headers: @job.fiscal_context_headers)
  end

  def defer_for_known_dgii_incident(document)
    commit_result(document, {}, {
      status: 'queued', stage: 'ready_to_transmit', sequence_status: 'reserved',
      next_attempt_at: RETRY_INTERVAL.from_now,
      last_error_code: 'DGII_STATUS_DEGRADED',
      last_error_message: 'El monitor de DGII reporta incidencias. El envío se reintentará en 5 minutos.'
    })
  end

  def known_dgii_incident_for_document_environment?(snapshot)
    prepared = (@job.prepared_payload || {}).with_indifferent_access
    context = (prepared[:fiscalContext] || {}).with_indifferent_access
    DgiiServiceStatus.environment_degraded?(snapshot, context[:environment] || @job.payload['_dgii_environment'])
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
    if @job.rfce?
      response = client(75).create_one(rfce_status_parameters, after_path: 'summary-status')
      data = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}
      return true if successful?(response) && rfce_status_not_found?(data[:estado])
      unless successful?(response) && normalize_fiscal_status(data[:estado])
        retry_or_review_rfce(code: 'RFCE_PRE_SEND_CHECK_PENDING',
          message: 'No se confirmó la ausencia del resumen; el XML no se retransmitió.')
        return false
      end
      fiscal_status = normalize_fiscal_status(data[:estado])
      rejection_message = sanitize_dgii_message(fiscal_message(data) || 'DGII rechazó el comprobante.') if fiscal_status == 'rejected'
      attrs = { status: fiscal_status, fiscal_status: fiscal_status,
        sequence_status: data[:secuenciaUtilizada] == false && fiscal_status == 'rejected' ? 'unused' : 'used',
        stage: 'resolved', next_attempt_at: nil, resolved_at: Time.current,
        last_error_code: rejection_message ? 'DGII_REJECTED' : nil,
        last_error_message: rejection_message }.merge(drive_archive_attributes(data))
      commit_result(document, rejection_message ? data.merge(message: rejection_message) : data, attrs)
    else
      response = client(75).get_all(after_path: 'reconcile', parameters: { encf: @job.encf })
      records = response[:data]
      unless successful?(response) && valid_track_records?(records)
        retry_or_review_reconciliation(data: { code: 'INVALID_PRE_SEND_CHECK' })
        return false
      end
      return true if records.empty?
      track_ids = records.map { |item| item['trackId'] || item[:trackId] }.uniq
      finish(status: track_ids.one? ? 'sent_pending_validation' : 'unknown', stage: 'reconcile',
        sequence_status: 'used', track_id: track_ids.first, track_ids: track_ids,
        next_attempt_at: RETRY_INTERVAL.from_now,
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

  def prepare_payload(document, &on_failure)
    failure = on_failure || method(:defer_preparation_failure)
    begin
      prepared_response = client(90).create_one({ document: @job.payload }, after_path: 'prepare')
    rescue Faraday::Error => error
      failure.call(error.class.name, safe_error_message(error))
      return
    end

    unless successful?(prepared_response)
      error_data = prepared_response[:data]
      code = (error_data['code'] || error_data[:code]) if error_data.is_a?(Hash)
      code ||= 'PREPARE_FAILED'
      failure.call(code, prepared_response[:message])
      return
    end

    prepared = prepared_response[:data].is_a?(Hash) ? prepared_response[:data] : {}
    signed_xml = prepared['signedXml'] || prepared[:signedXml]
    unless signed_xml.present?
      failure.call('MISSING_SIGNED_XML', 'El firmador no devolvió el e-CF firmado.')
      return
    end

    metadata = prepared.except('signedXml', :signedXml, 'signedExtendedXml', :signedExtendedXml)
    security_code = prepared['securityCode'] || prepared[:securityCode] ||
      prepared['security_code'] || prepared[:security_code] ||
      prepared.dig('qrData', 'codigoseguridad') || prepared.dig(:qrData, :codigoseguridad)
    qr_url = prepared['qr_url_dgii'] || prepared[:qr_url_dgii] || prepared['qrUrlDgii'] || prepared[:qrUrlDgii]
    unless qr_url.present? && security_code.present?
      failure.call('MISSING_QR_DATA', 'El firmador no devolvió la URL del QR y el código de seguridad.')
      return
    end

    @job.with_active_lease!(@lease_token) do
      @job.update!(prepared_payload: metadata, signed_xml: signed_xml,
        signed_extended_xml: prepared['signedExtendedXml'] || prepared[:signedExtendedXml],
        signed_xml_sha256: Digest::SHA256.hexdigest(signed_xml),
        stage: @job.stage == 'direct_preparing' ? 'direct_preparing' : 'ready_to_transmit')
      document_updates = {
        dgii_send_status: 'sending', dgii_fiscal_status: nil,
        # Persist all signed representation data before the transmission starts.
        dgii_sequence_status: 'reserved',
        fecha_hora_firma: prepared['fechaHoraFirma'] || prepared[:fechaHoraFirma],
        xml_file_name: prepared['fileName'] || prepared[:fileName],
        qr_url_dgii: qr_url
      }
      document_updates[:security_code] = security_code
      testecf_expiry = prepared['testEcfSequenceExpiry'] || prepared[:testEcfSequenceExpiry]
      if document.is_a?(CabeceraFactura) && testecf_expiry.present?
        document_updates[:fecha_valida] = Time.zone.strptime(testecf_expiry, '%d-%m-%Y')
      end
      reason = prepared['razon'] || prepared[:razon]
      document_updates[:razon] = reason if document.is_a?(Nota) && reason.present?
      document.update_columns(document_updates)
    end
    @job.prepared_payload.merge('signedXml' => signed_xml,
      'signedExtendedXml' => prepared['signedExtendedXml'] || prepared[:signedExtendedXml])
  end

  def defer_preparation_failure(code, message, contingency: nil)
    finish(status: 'queued', stage: 'preparing', next_attempt_at: RETRY_INTERVAL.from_now,
      dgii_contingency: contingency, last_error_code: code,
      last_error_message: message.presence || 'Falló la preparación del e-CF; se reintentará en 5 minutos.')
  end

  def process_transmission_response(document, response, direct: false)
    data = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}
    fiscal_status = normalize_fiscal_status(data[:estado])
    if successful?(response) || fiscal_status == 'rejected'
      sequence_status = if fiscal_status == 'rejected' && data[:secuenciaUtilizada] == false && !sequence_used?(data)
        'unused'
      elsif fiscal_status.present? || data[:trackId].present? || sequence_used?(data)
        'used'
      else
        'unknown'
      end
      status = fiscal_status || (data[:trackId].present? ? 'sent_pending_validation' : 'unknown')

      rejection_message = sanitize_dgii_message(fiscal_message(data, response[:message]) || 'DGII rechazó el comprobante.') if fiscal_status == 'rejected'
      return handle_rejected_note(document, data.merge(message: rejection_message), sequence_status, rejection_message) if fiscal_status == 'rejected' && document.is_a?(Nota)

      attributes = {
        status: status,
        stage: %w[sent_pending_validation unknown].include?(status) ? 'reconcile' : 'resolved',
        fiscal_status: fiscal_status,
        sequence_status: sequence_status,
        track_id: data[:trackId],
        track_ids: data[:trackId].present? ? [data[:trackId]] : [],
        next_attempt_at: %w[sent_pending_validation unknown].include?(status) ? RETRY_INTERVAL.from_now : nil,
        last_error_code: nil,
        last_error_message: fiscal_status == 'rejected' ? rejection_message : nil,
        resolved_at: fiscal_status.present? ? Time.current : nil
      }.merge(drive_archive_attributes(data))
      commit_result(document, fiscal_status == 'rejected' ? data.merge(message: rejection_message) : data, attributes)
    else
      error_data = data
      if error_data[:trackId].blank? && !sequence_used?(error_data) && error_data[:transmissionStatus] == 'not_started'
        attrs = { status: 'queued', stage: 'ready_to_transmit',
          sequence_status: 'reserved', next_attempt_at: RETRY_INTERVAL.from_now,
          last_error_code: error_data[:code] || 'DGII_TRANSMISSION_NOT_STARTED',
          last_error_message: transmission_failure_message(response, error_data, fallback: 'No se pudo iniciar la transmisión a DGII; el e-CF firmado queda en cola.') }
        attrs[:dgii_contingency] = true if direct
        commit_result(document, error_data, attrs)
        return
      end
      if error_data[:trackId].present?
        attrs = { status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
          track_id: error_data[:trackId], track_ids: [error_data[:trackId]],
          attempt_stage: 'transmitting', next_attempt_at: RETRY_INTERVAL.from_now,
          **drive_archive_attributes(error_data),
          last_error_code: error_data[:code] || 'DGII_STATUS_PENDING',
          last_error_message: 'DGII recibió el e-CF; se consultará el resultado fiscal.' }
        commit_result(document, error_data, attrs)
        return
      end
      attrs = { status: 'unknown', sequence_status: 'unknown', track_id: nil,
        attempt_stage: 'transmitting', next_attempt_at: RETRY_INTERVAL.from_now,
        last_error_code: error_data[:code] || 'DGII_TRANSMISSION_UNKNOWN',
        last_error_message: transmission_failure_message(response, error_data, fallback: 'El resultado del envío requiere reconciliación.') }
      commit_result(document, error_data, attrs)
    end
  end

  def reconcile_track_id(document)
    if @job.track_id.blank? || Array(@job.track_ids).many?
      if @job.rfce?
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
      if track_ids.empty? && @job.track_id.present?
        retry_or_review_reconciliation(data: { 'code' => 'PREVIOUSLY_REPORTED_TRACK_ID_MISSING' })
        return
      end
      if track_ids.empty?
        queue_transmission_retry_after_not_found(
          code: 'TRACK_ID_NOT_FOUND',
          message: 'DGII aún no encuentra el e-CF. Se volverá a consultar antes de reenviar el mismo XML firmado.'
        )
        return
      end

      @job.with_active_lease!(@lease_token) { document.update_columns(trackId: track_ids.first, dgii_send_status: track_ids.one? ? 'sent_pending_validation' : 'unknown', dgii_sequence_status: 'used') }
      if track_ids.many?
        finish(status: 'unknown', stage: 'reconcile', sequence_status: 'used',
          track_id: track_ids.first, track_ids: track_ids, next_attempt_at: RETRY_INTERVAL.from_now,
          **drive_archive_attributes({}), last_error_code: 'DUPLICATE_TRACK_IDS',
          last_error_message: 'DGII reportó más de un TrackId para el e-NCF; el worker volverá a conciliar en 5 minutos.')
      else
        finish(status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
          track_id: track_ids.first, track_ids: track_ids, **drive_archive_attributes({}), next_attempt_at: RETRY_INTERVAL.from_now,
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
      rejection_message = sanitize_dgii_message(fiscal_message(data) || 'DGII rechazó el comprobante.') if fiscal_status == 'rejected'
      return handle_rejected_note(document, data.merge(message: rejection_message), sequence_status, rejection_message) if fiscal_status == 'rejected' && document.is_a?(Nota)
      attrs = { status: fiscal_status, stage: 'resolved', fiscal_status: fiscal_status,
        sequence_status: sequence_status, track_ids: [@job.track_id], resolved_at: Time.current, next_attempt_at: nil,
        last_error_code: nil, last_error_message: fiscal_status == 'rejected' ? rejection_message : nil }.merge(drive_archive_attributes(data))
      result_data = data.merge(trackId: @job.track_id)
      result_data[:message] = rejection_message if rejection_message
      commit_result(document, result_data, attrs)
    else
      finish(status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
        next_attempt_at: RETRY_INTERVAL.from_now)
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
      rejection_message = sanitize_dgii_message(fiscal_message(data) || 'DGII rechazó el comprobante.') if fiscal_status == 'rejected'
      sequence_status = data[:secuenciaUtilizada] == false && fiscal_status == 'rejected' ? 'unused' : 'used'
      attributes = {
        status: fiscal_status, stage: 'resolved', fiscal_status: fiscal_status,
        sequence_status: sequence_status, next_attempt_at: nil,
        resolved_at: Time.current, last_error_code: fiscal_status == 'rejected' ? 'DGII_REJECTED' : nil,
        last_error_message: rejection_message
      }.merge(drive_archive_attributes(data))
      commit_result(document, rejection_message ? data.merge(message: rejection_message) : data, attributes)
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
    finish(status: 'unknown', stage: 'reconcile', sequence_status: 'unknown',
      next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: code,
      last_error_message: message.presence || 'Falló la consulta técnica del estado del resumen; se reintentará en 5 minutos.')
  end

  def queue_transmission_retry_after_not_found(code:, message:)
    if venta_electronica_contable? || reemplazo_fiscal_contable?
      finish(status: 'unknown', stage: 'reconcile', sequence_status: 'unknown',
        next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: code,
        last_error_message: 'La venta contable tiene un envío incierto. Se consultará a DGII sin retransmitir.')
      return
    end
    if nota_local_contable? || (@job.document_type == 'Nota' && Contabilidad::ReservaNotaCreditoVentaFx.nota_fx?(@job.document))
      finish(status: 'unknown', stage: 'reconcile', sequence_status: 'unknown',
        next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: code,
        last_error_message: 'La nota FX tiene un envío incierto. Se consultará a DGII sin retransmitir.')
      return
    end
    if @job.signed_xml_ciphertext.blank?
      finish(status: 'needs_review', stage: 'reconcile', sequence_status: 'unknown',
        next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: 'ORIGINAL_SIGNED_XML_MISSING',
        last_error_message: 'Falta el XML original de un envío incierto. Se continuará consultando a DGII sin retransmitir.')
      return
    end

    finish(status: 'queued', stage: 'ready_to_transmit', sequence_status: 'reserved',
      attempt_stage: 'reconcile', track_id: nil, track_ids: [], reconciliation_attempts: 0,
      next_attempt_at: RETRY_INTERVAL.from_now, last_error_code: code,
      last_error_message: "#{message} Próximo intento en 5 minutos.")
  end

  def rfce_status_parameters
    metadata = (@job.prepared_payload || {}).with_indifferent_access
    qr_data = (metadata[:qrData] || {}).with_indifferent_access
    buyer = @job.payload['NoCliente_rnc'] || @job.payload[:NoCliente_rnc] ||
      @job.payload.dig('cliente', 'rnc') || @job.payload.dig(:cliente, :rnc)
    buyer = nil if buyer.to_s.strip.in?(%w[---------- N/A NULL])
    {
      encf: qr_data[:encf].presence || @job.encf,
      rncemisor: qr_data[:rncemisor].presence || original_qr_issuer,
      securityCode: qr_data[:codigoseguridad].presence || metadata[:securityCode] || @job.document&.security_code,
      rncComprador: buyer.presence
    }.compact_blank
  end

  def original_qr_issuer
    query = URI.parse(@job.document&.qr_url_dgii.to_s).query.to_s
    URI.decode_www_form(query).find { |key, _| key.casecmp?('rncemisor') }&.last
  rescue URI::InvalidURIError, ArgumentError
    nil
  end

  def rfce_status_not_found?(value)
    normalized = value.to_s.strip.downcase
    normalized.include?('no encontrado') || normalized.include?('no fue encontrado') ||
      normalized.include?('no fue encontrada') || normalized == 'not found'
  end

  def rfce_status_in_process?(value)
    ['en proceso', 'in process', 'processing'].include?(value.to_s.strip.downcase)
  end

  def handle_rejected_note(document, data, sequence_status, rejection_message)
    @job.with_active_lease!(@lease_token) do
      if reverse_rejected_note_balance(document)
        attrs = { status: 'rejected', stage: 'resolved', fiscal_status: 'rejected',
          sequence_status: sequence_status, track_id: data[:trackId] || @job.track_id,
          resolved_at: Time.current, next_attempt_at: nil, last_error_code: 'DGII_REJECTED', last_error_message: rejection_message }
        attrs.merge!(drive_archive_attributes(data))
        persist_document_result(document, data, attrs)
        finish(attrs)
      else
        message = sanitize_dgii_message([rejection_message, 'No se pudo revertir el balance asociado.'].join(' '))
        attrs = { status: 'needs_review', stage: 'resolved', fiscal_status: 'rejected',
          sequence_status: sequence_status, track_id: data[:trackId] || @job.track_id,
          resolved_at: nil, next_attempt_at: nil,
          last_error_code: 'NOTE_BALANCE_REVERSAL_FAILED', last_error_message: message }
        attrs.merge!(drive_archive_attributes(data))
        persist_document_result(document, data.merge(message: message), attrs, preserve_economic_state: true)
        finish(attrs)
      end
    end
    true
  end

  def reverse_rejected_note_balance(document)
    success = false
    Nota.transaction(requires_new: true) do
      document.lock!
      success = !document.estado? || document.revert_movimientos_facturas.status_valid
      raise ActiveRecord::Rollback unless success
    end
    success
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_note_balance_reversal_failed', job_id: @job.id, code: error.class.name }.to_json)
    false
  end

  def retry_or_review_reconciliation(response)
    status = @job.track_id.present? && !Array(@job.track_ids).many? ? 'sent_pending_validation' : 'unknown'
    sequence_status = @job.track_id.present? ? 'used' : 'unknown'
    finish(status: status, stage: 'reconcile', sequence_status: sequence_status,
      next_attempt_at: RETRY_INTERVAL.from_now,
      last_error_code: response.dig(:data, 'code') || 'TRACK_STATUS_QUERY_FAILED',
      last_error_message: 'La conciliación automática se reintentará en 5 minutos.')
  end

  def normalize_fiscal_status(value)
    case value.to_s.strip.downcase
    when 'aceptado', 'accepted' then 'accepted'
    when 'aceptado condicional', 'aceptado_condicional', 'accepted conditional', 'accepted_conditional' then 'accepted_conditional'
    when 'rechazado', 'rejected' then 'rejected'
    end
  end

  def fiscal_message(data, fallback = nil)
    messages = Array(data[:mensajes]).filter_map do |item|
      item.is_a?(Hash) ? item.with_indifferent_access[:valor].presence : item.to_s.presence
    end
    messages.join(' ').presence || data[:message].presence || fallback.presence
  end

  def sanitize_dgii_message(value)
    value.to_s.gsub(/https?:\/\/\S+/, '[endpoint]').truncate(1000)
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
    return true if data[:secuenciaUtilizada] == true || data[:sequenceStatus] == 'used'

    Array(data[:mensajes]).any? do |message|
      message.is_a?(Hash) && (message['codigo'] || message[:codigo]).to_s == '75'
    end
  end

  def commit_result(document, data, attributes)
    @job.with_active_lease!(@lease_token) do
      persist_document_result(document, data, attributes)
      finish(attributes)
    end
  end

  def persist_document_result(document, data, attributes, preserve_economic_state: false)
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
        document.dgii_contingency
      end,
      trackId: data[:trackId].presence || @job.track_id,
      fecha_hora_firma: signed_metadata[:fechaHoraFirma].presence || document.fecha_hora_firma || data[:fecha_hora_firma],
      security_code: signed_metadata[:securityCode].presence || document.security_code || data[:security_code],
      xml_file_name: signed_metadata[:fileName].presence || document.xml_file_name || data[:xml_file_name],
      qr_url_dgii: signed_metadata[:qr_url_dgii].presence || document.qr_url_dgii || data[:qr_url_dgii],
      dgii_message: data[:message].presence || document.dgii_message
    }
    updates[:is_aceptada] = legacy_fiscal_label if legacy_fiscal_label
    if fiscal_status == 'rejected' && !preserve_economic_state && (
      document.is_a?(Nota) ||
      replacement_invoice?(document)
    )
      updates[:estado] = false
    end
    @job.with_active_lease!(@lease_token) do
      document.update_columns(updates)
      finish_invoice_replacement(document, fiscal_status) if document.is_a?(CabeceraFactura) && fiscal_status.present?
    end
    if fiscal_status == 'rejected'
      @job.update_columns(customer_delivery_status: 'not_applicable',
        customer_delivery_completed_at: Time.current, updated_at: Time.current)
    end
  end

  def finish_invoice_replacement(document, fiscal_status)
    return unless replacement_invoice?(document)
    return if ReemplazoFiscalElectronico.exists?(factura_fiscal_id: document.id)

    reference = document.document_reference_as_referenced
    origin = reference.document_origin

    origin.with_lock do
      if fiscal_status == 'rejected'
        origin.update!(estado: true, is_ncf_modificado: false)
      elsif !document.movimientos_viaje.exists?
        origin.movimientos_viaje.find_each { |movimiento| movimiento.update!(cabecera_factura: document) }
      end
    end
  end

  def replacement_invoice?(document)
    return false unless document.is_a?(CabeceraFactura)

    reference = document.document_reference_as_referenced
    origin = reference&.document_origin
    origin.is_a?(CabeceraFactura) && origin.document_reference_as_origin&.id == reference.id
  end

  def dispatch_customer_delivery(document, result, fiscal_status)
    return unless %w[accepted accepted_conditional].include?(fiscal_status)
    return unless @job.customer_delivery_status == 'pending'
    if document.is_a?(CabeceraFactura) && (reemplazo = ReemplazoFiscalElectronico.find_by(factura_fiscal_id: document.id))
      return unless reemplazo.estado == 'aplicado'
    end
    if document.is_a?(CabeceraFactura) && (reconocimiento = ReconocimientoVentaElectronica.find_by(cabecera_factura_id: document.id))
      return unless reconocimiento.estado == 'aplicado'
    end
    if document.is_a?(Nota) && (reserva = ReservaNotaCreditoElectronicaLocal.find_by(nota_id: document.id))
      return unless reserva.estado == 'aplicado'
    end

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
    contingency = attributes.delete(:dgii_contingency)
    contingency = false if attributes[:fiscal_status].present?
    updated = @job.finish!(attributes.merge(lease_token: @lease_token)) do
      if (document = @job.document)
        updates = { dgii_send_status: attributes[:status] }
        updates[:dgii_fiscal_status] = attributes[:fiscal_status] if attributes.key?(:fiscal_status)
        updates[:dgii_sequence_status] = attributes[:sequence_status] if attributes.key?(:sequence_status)
        updates[:dgii_contingency] = contingency unless contingency.nil?
        document.update_columns(updates)
      end
    end
    @finished = true if updated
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
end
