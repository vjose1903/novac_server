class DgiiSendJobsController < ApplicationController
  before_action :authorize_read_access!, only: [:index, :show, :operations, :find_xml, :finish_initial_wait, :socket_ticket]
  before_action :authorize_operations_access!, only: [:reconcile, :retry, :force_retry, :confirm_not_received, :bulk_retry, :pause, :resume, :resume_transmissions, :bulk_force_retry]
  before_action :set_job, only: [:show, :find_xml, :reconcile, :retry, :force_retry, :confirm_not_received, :finish_initial_wait]

  def operations
    render json: { data: DgiiWorkerControl.operations_snapshot }
  end

  def socket_ticket
    ticket = Rails.application.message_verifier("dgii_send_jobs_socket").generate(
      current_user.id.to_s,
      expires_in: 1.minute,
      purpose: "dgii_send_jobs_socket"
    )
    render json: { data: { ticket: ticket, expires_in: 60 } }, status: :ok
  end

  def pause
    DgiiWorkerControl.pause!(params[:reason])
    render json: { data: DgiiWorkerControl.operations_snapshot }
  end

  def resume
    DgiiWorkerControl.resume!
    render json: { data: DgiiWorkerControl.operations_snapshot }
  end

  def resume_transmissions
    released_jobs = DgiiWorkerControl.reactivate_transmissions!
    unless released_jobs
      render json: { msg: ['La pausa automática ya no está activa. Actualice el estado de la cola.'] }, status: :conflict
      return
    end

    Rails.logger.warn({ event: 'dgii_circuit_manually_reactivated', user_id: current_user.id, released_jobs: released_jobs }.to_json)
    render json: { data: DgiiWorkerControl.operations_snapshot,
      msg: "Se reactivaron los envíos, se reinició el contador de fallos y se adelantaron #{released_jobs} trabajos pausados." }
  end

  def bulk_force_retry
    count = 0
    DgiiSendJob.where(status: 'queued', stage: 'ready_to_transmit',
      last_error_code: %w[RFCE_NOT_FOUND TRACK_ID_NOT_FOUND])
      .where('next_attempt_at > ?', Time.current).find_each do |job|
      job.with_lock do
        if force_retry_available?(job) && !(job.lease_token.present? && job.lease_expires_at&.future?)
          job.update!(next_attempt_at: Time.current)
          count += 1
        end
      end
    end
    Rails.logger.warn({ event: 'dgii_bulk_retry_forced', user_id: current_user.id, jobs: count }.to_json)
    render json: { data: { enqueued: count } }
  end

  def bulk_retry
    raw_ids = Array(params[:ids])
    ids = if params[:all] == true
      DgiiSendJob.where(status: 'needs_review', fiscal_status: nil, sequence_status: 'reserved')
        .where(track_id: [nil, '']).where("signed_xml_ciphertext IS NULL OR signed_xml_ciphertext = '' OR last_error_code = ?", 'DGII_TRANSMISSION_NOT_STARTED').pluck(:id)
    else
      raw_ids.map { |id| Integer(id.to_s, 10) rescue nil }.compact.uniq.first(100)
    end
    result = { enqueued: 0, omitted: 0, rejected: 0 }
    ids.each do |id|
      job = DgiiSendJob.find_by(id: id)
      unless job
        result[:rejected] += 1
        next
      end

      job.with_lock do
        if retryable_without_transmission?(job) && !(job.lease_token.present? && job.lease_expires_at&.future?)
          job.update!(status: 'queued', stage: job.signed_xml_ciphertext.present? ? 'ready_to_transmit' : 'preparing',
            next_attempt_at: Time.current, lease_token: nil, lease_expires_at: nil,
            last_error_code: nil, last_error_message: nil, resolved_at: nil)
          job.document&.update_columns(dgii_send_status: 'queued', is_aceptada: 'Pendiente')
          result[:enqueued] += 1
        else
          result[:omitted] += 1
        end
      end
    end
    result[:omitted] += [raw_ids.length - ids.length, 0].max
    render json: { data: result }
  end

  def index
    jobs = DgiiSendJob.order(created_at: :desc)
    jobs = jobs.where(status: params[:status]) if DgiiSendJob::STATUSES.include?(params[:status].to_s)
    jobs = jobs.where(fiscal_status: params[:fiscal_status]) if DgiiSendJob::FISCAL_STATUSES.include?(params[:fiscal_status].to_s)
    jobs = jobs.where(document_type: params[:document_type]) if %w[CabeceraFactura Nota].include?(params[:document_type])
    jobs = jobs.where(document_id: params[:document_id].to_i) if params[:document_id].to_s.match?(/\A\d+\z/)
    if filter_value(:encf).present?
      term = "%#{ActiveRecord::Base.sanitize_sql_like(filter_value(:encf).first(40))}%"
      jobs = jobs.where("payload ->> 'numero_comprobante' ILIKE ?", term)
    end
    if params[:contingency].to_s.in?(%w[true false])
      contingency = ActiveModel::Type::Boolean.new.cast(params[:contingency])
      jobs = jobs.where(
        "(document_type = 'CabeceraFactura' AND document_id IN (SELECT id FROM cabecera_facturas WHERE dgii_contingency = :flag)) OR " \
        "(document_type = 'Nota' AND document_id IN (SELECT id FROM notas WHERE dgii_contingency = :flag))",
        flag: contingency
      )
    end
    if params[:cliente_id].to_s.match?(/\A\d+\z/)
      cliente_id = params[:cliente_id].to_i
      facturas = CabeceraFactura.where(cliente_id: cliente_id).select(:id)
      notas = Nota.where(cliente_id: cliente_id).select(:id)
      jobs = jobs.where("(document_type = 'CabeceraFactura' AND document_id IN (?)) OR (document_type = 'Nota' AND document_id IN (?))", facturas, notas)
    elsif filter_value(:cliente).present?
      term = "%#{ActiveRecord::Base.sanitize_sql_like(filter_value(:cliente).strip.first(80).downcase)}%"
      facturas = CabeceraFactura.left_joins(:cliente).where(
        "LOWER(concat_ws(' ', clientes.nombre, clientes.apellido, cabecera_facturas.\"NoCliente_nombre\")) LIKE ?", term
      ).select(:id)
      notas = Nota.left_joins(:cliente).where(
        "LOWER(concat_ws(' ', clientes.nombre, clientes.apellido, notas.no_cliente_nombre)) LIKE ?", term
      ).select(:id)
      jobs = jobs.where("(document_type = 'CabeceraFactura' AND document_id IN (?)) OR (document_type = 'Nota' AND document_id IN (?))", facturas, notas)
    end
    if (fecha_desde = parse_filter_date(params[:fecha_desde]))
      jobs = jobs.where('dgii_send_jobs.created_at >= ?', fecha_desde.beginning_of_day)
    end
    if (fecha_hasta = parse_filter_date(params[:fecha_hasta]))
      jobs = jobs.where('dgii_send_jobs.created_at <= ?', fecha_hasta.end_of_day)
    end

    page = [params[:page].to_i, 1].max
    per_page = [[params[:per_page].to_i, 50].min, 1].max
    total = jobs.count
    data = jobs.offset((page - 1) * per_page).limit(per_page).map { |job| safe_job_data(job) }
    render json: { data: data, total_registros: total, page: page, per_page: per_page }
  end

  def show
    render json: { data: safe_job_data(@job).merge(attempt_history: @job.attempt_records.order(:attempt_number).map { |attempt| safe_attempt_data(attempt) }) }
  end

  def find_xml
    unless @job.document_type == 'CabeceraFactura'
      render json: { msg: ['La búsqueda de XML en Drive solo está disponible para facturas.'] }, status: :unprocessable_entity
      return
    end

    encf = @job.encf.presence || @job.payload['numero_comprobante'] || @job.payload[:numero_comprobante]
    lookup_response = BaseRequest::Client.new('novac-dgii', timeout: 75, open_timeout: 15, custom_headers: @job.fiscal_context_headers)
      .get_all(after_path: 'xml', parameters: { encf: encf })
    unless lookup_response[:status].to_i.between?(200, 299)
      status = lookup_response[:status].to_i == 404 ? :not_found : :bad_gateway
      message = lookup_response[:status].to_i == 404 ? 'No se encontró el XML en la carpeta configurada de Google Drive.' : 'No fue posible buscar el XML en Google Drive.'
      render json: { msg: [message] }, status: status
      return
    end

    file = lookup_response[:data] || {}
    url = file['url'] || file[:url] || file['webViewLink'] || file[:webViewLink]
    file_name = file['fileName'] || file[:fileName]
    uri = URI.parse(url.to_s) rescue nil
    unless file_name.present? && uri&.scheme == 'https' && uri.host == 'drive.google.com'
      render json: { msg: ['Google Drive no devolvió un enlace válido para el XML.'] }, status: :bad_gateway
      return
    end

    render json: { data: { url: url, file_name: File.basename(file_name) } }
  rescue StandardError => error
    Rails.logger.error({ event: 'dgii_drive_xml_lookup_failed', job_id: @job&.id, error: error.class.name }.to_json)
    render json: { msg: ['No fue posible buscar el XML en Google Drive.'] }, status: :bad_gateway
  end

  # This action only restarts idempotent status reconciliation. It never retries
  # a DGII reception POST, especially when the result is unknown.
  def reconcile
    manual_lookup = manual_track_lookup_available?(@job) || manual_rfce_lookup_available?(@job)
    can_reconcile = manual_lookup || %w[unknown sent_pending_validation].include?(@job.status) ||
      (@job.status == 'needs_review' && @job.track_id.present? && @job.fiscal_status.blank? && !Array(@job.track_ids).many?)
    unless can_reconcile
      render json: { msg: ['Solo se puede reconciliar un envío desconocido o pendiente de validación.'] }, status: :conflict
      return
    end
    return buscar_track_ids_para_revision if manual_lookup

    updated = @job.with_lock do
      can_reconcile_now = manual_track_lookup_available?(@job) || manual_rfce_lookup_available?(@job) ||
        %w[unknown sent_pending_validation].include?(@job.status) ||
        (@job.status == 'needs_review' && @job.track_id.present? && @job.fiscal_status.blank? && !Array(@job.track_ids).many?)
      if !can_reconcile_now || (@job.lease_token.present? && @job.lease_expires_at&.future?)
        false
      else
        @job.update!(status: @job.track_id.present? ? 'sent_pending_validation' : 'unknown',
          stage: 'reconcile', next_attempt_at: Time.current,
          reconciliation_attempts: @job.status == 'needs_review' ? 0 : @job.reconciliation_attempts,
          lease_token: nil, lease_expires_at: nil, last_error_code: nil, last_error_message: nil)
        @job.document&.update_columns(dgii_send_status: @job.status)
        true
      end
    end
    unless updated
      render json: { msg: ['El trabajo cambió o está siendo procesado. Actualice el detalle antes de continuar.'] }, status: :conflict
      return
    end
    message = manual_lookup ? 'Se inició la búsqueda del e-NCF en DGII. No se retransmitirá el comprobante.' : 'Se solicitó la consulta del resultado DGII.'
    render json: { data: safe_job_data(@job.reload), msg: message }
  end

  def confirm_not_received
    unless params[:confirm] == true && manual_retry_confirmation_available?(@job)
      render json: { msg: ['Para reenviar, confirme la revisión manual y consulte primero el e-NCF en DGII.'] }, status: :conflict
      return
    end

    return confirm_rfce_not_received if rfce_job?(@job)

    encf = @job.encf.presence || @job.payload['numero_comprobante'] || @job.payload[:numero_comprobante]
    response = BaseRequest::Client.new('novac-dgii', timeout: 75, open_timeout: 15, custom_headers: @job.fiscal_context_headers)
      .get_all(after_path: 'reconcile', parameters: { encf: encf })
    unless response[:status].to_i.between?(200, 299)
      Rails.logger.error({ event: 'dgii_manual_review_lookup_failed', job_id: @job.id, code: response.dig(:data, 'code') }.to_json)
      render json: { msg: ['No fue posible confirmar el estado en DGII. El comprobante no se reencoló.'] }, status: :bad_gateway
      return
    end

    records = response[:data]
    unless records.is_a?(Array) && records.all? { |record| record.is_a?(Hash) && (record['trackId'] || record[:trackId]).present? }
      Rails.logger.error({ event: 'dgii_manual_review_unexpected_response', job_id: @job.id }.to_json)
      render json: { msg: ['DGII devolvió una respuesta inesperada. El comprobante no se reencoló.'] }, status: :bad_gateway
      return
    end

    track_ids = records.filter_map { |record| record['trackId'] || record[:trackId] }.uniq
    now = Time.current
    result = @job.with_lock do
      unless manual_retry_confirmation_available?(@job) && !(@job.lease_token.present? && @job.lease_expires_at&.future?)
        next :no_longer_reviewable
      end

      if track_ids.one?
        @job.update!(status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
          track_id: track_ids.first, track_ids: track_ids, next_attempt_at: now,
          reconciliation_attempts: 0, resolved_at: nil, last_error_code: nil, last_error_message: nil,
          attempts: @job.attempts + 1, last_attempt_at: now)
        @job.attempt_records.create!(attempt_number: @job.attempts, stage: 'manual_review',
          status: 'sent_pending_validation', track_id: track_ids.first,
          error_code: 'TRACK_ID_FOUND_BEFORE_RESEND',
          error_message: 'DGII encontró un TrackId; se canceló el reenvío y se continuará la reconciliación.',
          started_at: now, finished_at: now)
        @job.document&.update_columns(trackId: track_ids.first, dgii_send_status: 'sent_pending_validation',
          dgii_sequence_status: 'used', is_aceptada: 'Pendiente')
        :track_found
      elsif track_ids.many?
        @job.update!(status: 'needs_review', stage: 'resolved', sequence_status: 'used',
          track_id: track_ids.first, track_ids: track_ids, next_attempt_at: nil,
          reconciliation_attempts: 0, last_error_code: 'DUPLICATE_TRACK_IDS',
          last_error_message: 'DGII reportó más de un TrackId para este e-NCF; no se retransmitió.',
          attempts: @job.attempts + 1, last_attempt_at: now)
        @job.attempt_records.create!(attempt_number: @job.attempts, stage: 'manual_review',
          status: 'needs_review', track_id: track_ids.first, error_code: 'DUPLICATE_TRACK_IDS',
          error_message: 'DGII reportó varios TrackIds; requiere revisión antes de continuar.',
          started_at: now, finished_at: now)
        @job.document&.update_columns(trackId: track_ids.first, dgii_send_status: 'needs_review',
          dgii_sequence_status: 'used')
        :multiple_tracks_found
      else
        @job.update!(status: 'queued', stage: 'ready_to_transmit', sequence_status: 'reserved',
          track_id: nil, track_ids: [], next_attempt_at: now,
          reconciliation_attempts: 0, resolved_at: nil,
          last_error_code: 'MANUAL_RETRY_AFTER_DGII_NOT_FOUND',
          last_error_message: "El usuario ##{current_user.id} confirmó reenvío tras una consulta final sin TrackId en DGII.",
          attempts: @job.attempts + 1, last_attempt_at: now)
        @job.attempt_records.create!(attempt_number: @job.attempts, stage: 'manual_review',
          status: 'queued', error_code: 'MANUAL_RETRY_AFTER_DGII_NOT_FOUND',
          error_message: "Usuario ##{current_user.id} confirmó reenvío; la consulta final a DGII no encontró TrackIds.",
          started_at: now, finished_at: now)
        @job.document&.update_columns(dgii_send_status: 'queued', dgii_sequence_status: 'reserved',
          is_aceptada: 'Pendiente')
        :requeued
      end
    end

    case result
    when :track_found
      render json: { data: safe_job_data(@job.reload), msg: 'DGII encontró un TrackId. No se reenvió; el estado se consultará en la cola.' }
    when :multiple_tracks_found
      render json: { data: safe_job_data(@job.reload), msg: 'DGII reportó varios TrackIds. No se reenvió y el trabajo requiere revisión manual.' }
    when :requeued
      Rails.logger.warn({ event: 'dgii_manual_retry_confirmed', job_id: @job.id, user_id: current_user.id }.to_json)
      render json: { data: safe_job_data(@job.reload), msg: 'La última consulta a DGII no encontró TrackIds. El mismo e-CF firmado se reencoló para envío.' }
    else
      render json: { msg: ['El estado del trabajo cambió durante la consulta. Actualice el detalle antes de continuar.'] }, status: :conflict
    end
  rescue Faraday::Error => error
    Rails.logger.error({ event: 'dgii_manual_review_lookup_error', job_id: @job.id, code: error.class.name }.to_json)
    render json: { msg: ['No fue posible confirmar el estado en DGII. El comprobante no se reencoló.'] }, status: :bad_gateway
  end

  def retry
    unless retryable_without_transmission?(@job)
      render json: { msg: ['Este trabajo no puede retransmitirse con seguridad; primero requiere reconciliación o revisión manual.'] }, status: :conflict
      return
    end

    @job.with_lock do
      if !retryable_without_transmission?(@job) || (@job.lease_token.present? && @job.lease_expires_at&.future?)
        render json: { msg: ['El trabajo está siendo procesado por otro worker.'] }, status: :conflict
        return
      end
      @job.update!(status: 'queued', stage: @job.signed_xml_ciphertext.present? ? 'ready_to_transmit' : 'preparing',
        next_attempt_at: Time.current, lease_token: nil, lease_expires_at: nil,
        last_error_code: nil, last_error_message: nil, resolved_at: nil)
      @job.document&.update_columns(dgii_send_status: 'queued', is_aceptada: 'Pendiente')
    end
    render json: { data: safe_job_data(@job.reload) }
  end

  # Compatibility endpoint: a timeout alone never authorizes contingency.
  def finish_initial_wait
    render json: { data: safe_job_data(@job.reload) }
  end

  def force_retry
    forced = @job.with_lock do
      if !force_retry_available?(@job) || (@job.lease_token.present? && @job.lease_expires_at&.future?)
        false
      else
        now = Time.current
        @job.update!(next_attempt_at: now)
        true
      end
    end

    unless forced
      render json: { msg: ['El envío ya no está esperando un reintento o está siendo procesado. Actualice el detalle.'] }, status: :conflict
      return
    end

    Rails.logger.warn({ event: 'dgii_manual_retry_forced', job_id: @job.id, user_id: current_user.id }.to_json)
    render json: { data: safe_job_data(@job.reload), msg: 'El próximo reintento se adelantó. La cola lo procesará ahora.' }
  end

  private

  def authorize_read_access!
    return if has_any_dgii_permission?(%w[factura_venta nota_credito nota_debito secuencia_comprobante])

    render json: { msg: ['No tienes permiso para consultar los envíos de facturación electrónica.'] }, status: :forbidden
  end

  def authorize_operations_access!
    return if has_any_dgii_permission?(%w[secuencia_comprobante])

    render json: { msg: ['No tienes permiso para operar la cola de envíos DGII.'] }, status: :forbidden
  end

  def has_any_dgii_permission?(permissions)
    return false unless current_user

    permissions.any? { |permission| current_user.verificateHasPermiso(permission).status_valid }
  end

  def set_job
    @job = DgiiSendJob.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { msg: ['No se encontró el envío DGII.'] }, status: :not_found
  end

  def safe_job_data(job)
    document = job.document
    {
      id: job.id,
      document_type: job.document_type,
      document_id: job.document_id,
      numero_comprobante: job.encf || job.payload['numero_comprobante'] || job.payload[:numero_comprobante],
      status: job.status,
      stage: job.stage,
      fiscal_status: job.fiscal_status,
      dgii_contingency: document&.dgii_contingency,
      dgii_print_mode: document&.dgii_print_mode,
      is_aceptada: document&.is_aceptada,
      qr_url_dgii: document&.qr_url_dgii,
      fecha_hora_firma: document&.fecha_hora_firma,
      security_code: document&.security_code.presence || prepared_security_code(job),
      dgii_message: document&.dgii_message,
      sequence_status: job.sequence_status,
      customer_delivery_status: job.customer_delivery_status,
      customer_delivery_started_at: job.customer_delivery_started_at,
      customer_delivery_completed_at: job.customer_delivery_completed_at,
      drive_archive_status: job.drive_archive_status,
      drive_archive_attempts: job.drive_archive_attempts,
      drive_archive_next_attempt_at: job.drive_archive_next_attempt_at,
      drive_archive_completed_at: job.drive_archive_completed_at,
      drive_archive_last_error: job.drive_archive_last_error,
      track_id: job.track_id,
      track_ids: job.track_ids,
      attempts: job.attempts,
      transmission_attempts: job.attempt_records.where.not(transmission_started_at: nil).count,
      reconciliation_attempts: job.reconciliation_attempts,
      next_attempt_at: job.next_attempt_at,
      last_attempt_at: job.last_attempt_at,
      last_error_code: job.last_error_code,
      last_error_message: job.last_error_message,
      signed_xml_sha256: job.signed_xml_sha256,
      created_at: job.created_at,
      updated_at: job.updated_at,
      resolved_at: job.resolved_at,
      retryable_without_transmission: retryable_without_transmission?(job),
      force_retry_available: force_retry_available?(job) && !(job.lease_token.present? && job.lease_expires_at&.future?),
      confirm_not_received_available: manual_retry_confirmation_available?(job)
    }
  end

  def safe_attempt_data(attempt)
    {
      attempt_number: attempt.attempt_number,
      stage: attempt.stage,
      status: attempt.status,
      fiscal_status: attempt.fiscal_status,
      track_id: attempt.track_id,
      request_id: attempt.request_id,
      transmission_started_at: attempt.transmission_started_at,
      error_code: attempt.error_code,
      error_message: attempt.error_message,
      started_at: attempt.started_at,
      finished_at: attempt.finished_at
    }
  end

  def parse_filter_date(value)
    Date.iso8601(value.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  def filter_value(key)
    value = params[key].to_s.strip
    return if value.blank? || %w[undefined null].include?(value.downcase)

    value
  end

  def retryable_without_transmission?(job)
    job.status == 'needs_review' && job.fiscal_status.blank? && job.track_id.blank? &&
      job.sequence_status == 'reserved' &&
      (job.signed_xml_ciphertext.blank? || job.last_error_code == 'DGII_TRANSMISSION_NOT_STARTED')
  end

  def force_retry_available?(job)
    job.status == 'queued' && job.stage == 'ready_to_transmit' && job.fiscal_status.blank? &&
      job.sequence_status == 'reserved' && job.signed_xml_ciphertext.present? &&
      job.next_attempt_at&.future? && %w[RFCE_NOT_FOUND TRACK_ID_NOT_FOUND].include?(job.last_error_code)
  end

  def manual_track_lookup_available?(job)
    job.status == 'needs_review' && job.track_id.blank? && job.sequence_status == 'unknown' && job.fiscal_status.blank?
  end

  def manual_rfce_lookup_available?(job)
    rfce_job?(job) && job.status == 'needs_review' && job.track_id.blank? && job.fiscal_status.blank? &&
      %w[RFCE_NOT_FOUND RFCE_IN_PROCESS RFCE_STATUS_UNKNOWN RFCE_POLL_LIMIT].include?(job.last_error_code)
  end

  # A manual lookup is synchronous so the operator can decide what to do now;
  # an empty result is never treated as proof until the explicit resend action
  # performs a second lookup immediately before requeueing.
  def buscar_track_ids_para_revision
    return buscar_estado_rfce_para_revision if rfce_job?(@job)

    encf = @job.encf.presence || @job.payload['numero_comprobante'] || @job.payload[:numero_comprobante]
    response = BaseRequest::Client.new('novac-dgii', timeout: 75, open_timeout: 15, custom_headers: @job.fiscal_context_headers)
      .get_all(after_path: 'reconcile', parameters: { encf: encf })
    unless response[:status].to_i.between?(200, 299)
      Rails.logger.error({ event: 'dgii_manual_review_lookup_failed', job_id: @job.id,
        code: response.dig(:data, 'code') }.to_json)
      render json: { msg: ['No fue posible consultar el e-NCF en DGII. El comprobante no se retransmitió.'] }, status: :bad_gateway
      return
    end

    records = response[:data]
    unless records.is_a?(Array) && records.all? { |record| record.is_a?(Hash) && (record['trackId'] || record[:trackId]).present? }
      Rails.logger.error({ event: 'dgii_manual_review_unexpected_response', job_id: @job.id }.to_json)
      render json: { msg: ['DGII devolvió una respuesta inesperada. El comprobante no se retransmitió.'] }, status: :bad_gateway
      return
    end

    track_ids = records.filter_map { |record| record['trackId'] || record[:trackId] }.uniq
    now = Time.current
    result = @job.with_lock do
      unless manual_track_lookup_available?(@job) && !(@job.lease_token.present? && @job.lease_expires_at&.future?)
        next :no_longer_reviewable
      end

      common = { attempts: @job.attempts + 1, last_attempt_at: now, reconciliation_attempts: 0 }
      if track_ids.one?
        @job.update!(common.merge(status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
          track_id: track_ids.first, track_ids: track_ids, next_attempt_at: now, resolved_at: nil,
          last_error_code: nil, last_error_message: nil, drive_archive_status: 'pending',
          drive_archive_next_attempt_at: now, drive_archive_last_error: nil))
        @job.document&.update_columns(trackId: track_ids.first, dgii_send_status: 'sent_pending_validation',
          dgii_sequence_status: 'used', is_aceptada: 'Pendiente')
        create_manual_lookup_attempt(now, 'sent_pending_validation', track_ids.first,
          'TRACK_ID_FOUND', 'DGII encontró el e-CF. Se consultará su estado fiscal; no se retransmitió.')
        :track_found
      elsif track_ids.many?
        @job.update!(common.merge(status: 'needs_review', stage: 'resolved', sequence_status: 'used',
          track_id: track_ids.first, track_ids: track_ids, next_attempt_at: nil,
          last_error_code: 'DUPLICATE_TRACK_IDS',
          last_error_message: 'DGII reportó varios TrackIds para este e-NCF; requiere revisión manual.',
          drive_archive_status: 'pending', drive_archive_next_attempt_at: now, drive_archive_last_error: nil))
        @job.document&.update_columns(trackId: track_ids.first, dgii_send_status: 'needs_review', dgii_sequence_status: 'used')
        create_manual_lookup_attempt(now, 'needs_review', track_ids.first,
          'DUPLICATE_TRACK_IDS', 'DGII reportó varios TrackIds. No se retransmitió y requiere revisión manual.')
        :multiple_tracks_found
      else
        @job.update!(common.merge(status: 'needs_review', stage: 'resolved', sequence_status: 'unknown',
          track_id: nil, track_ids: [], next_attempt_at: nil,
          last_error_code: 'TRACK_ID_NOT_FOUND',
          last_error_message: 'DGII no encuentra todavía el e-CF. Verifique el e-NCF en el portal antes de confirmar un reenvío.'))
        create_manual_lookup_attempt(now, 'needs_review', nil,
          'TRACK_ID_NOT_FOUND', 'La búsqueda manual no encontró TrackId. Se requiere verificar el e-NCF en DGII.')
        :no_track_found
      end
    end

    case result
    when :track_found
      render json: { data: safe_job_data(@job.reload), msg: 'DGII encontró un TrackId. No se retransmitió; se consultará el estado fiscal.' }
    when :multiple_tracks_found
      render json: { data: safe_job_data(@job.reload), msg: 'DGII encontró varios TrackIds. No se retransmitió y el caso requiere revisión manual.' }
    when :no_track_found
      render json: { data: safe_job_data(@job.reload), msg: 'DGII no encontró el e-NCF. Verifíquelo en el portal; luego podrá confirmar el reenvío.' }
    else
      render json: { msg: ['El estado cambió durante la consulta. Actualice el detalle antes de continuar.'] }, status: :conflict
    end
  rescue Faraday::Error => error
    Rails.logger.error({ event: 'dgii_manual_review_lookup_error', job_id: @job.id, code: error.class.name }.to_json)
    render json: { msg: ['No fue posible consultar el e-NCF en DGII. El comprobante no se retransmitió.'] }, status: :bad_gateway
  end

  def create_manual_lookup_attempt(now, status, track_id, code, message)
    @job.attempt_records.create!(attempt_number: @job.attempts, stage: 'manual_review',
      status: status, track_id: track_id, error_code: code, error_message: message,
      started_at: now, finished_at: now)
  end

  def manual_retry_confirmation_available?(job)
    expected_code = rfce_job?(job) ? 'RFCE_NOT_FOUND' : 'TRACK_ID_NOT_FOUND'
    manual_track_lookup_available?(job) && job.last_error_code == expected_code && job.signed_xml_ciphertext.present?
  end

  def rfce_job?(job)
    job.document_type == 'CabeceraFactura' &&
      (job.payload['TipoeCF'] || job.payload[:TipoeCF]).to_s == '32' &&
      (job.payload['total_factura'] || job.payload[:total_factura]).to_d < 250_000
  end

  def rfce_status_parameters(job)
    metadata = (job.prepared_payload || {}).with_indifferent_access
    qr_data = (metadata[:qrData] || {}).with_indifferent_access
    payload = job.payload.with_indifferent_access
    buyer = payload[:NoCliente_rnc].presence || payload.dig(:cliente, :rnc).presence
    buyer = nil if buyer.to_s.strip.in?(%w[---------- N/A NULL])
    {
      encf: qr_data[:encf].presence || job.encf || payload[:numero_comprobante],
      rncemisor: qr_data[:rncemisor],
      securityCode: qr_data[:codigoseguridad].presence || metadata[:securityCode] || metadata[:security_code] || job.document&.security_code,
      rncComprador: buyer
    }.compact_blank
  end

  def consulta_estado_rfce(job)
    BaseRequest::Client.new('novac-dgii', timeout: 75, open_timeout: 15, custom_headers: @job.fiscal_context_headers)
      .create_one(rfce_status_parameters(job), after_path: 'summary-status')
  end

  def buscar_estado_rfce_para_revision
    response = consulta_estado_rfce(@job)
    unless response[:status].to_i.between?(200, 299) && response[:data].is_a?(Hash)
      Rails.logger.error({ event: 'dgii_manual_rfce_lookup_failed', job_id: @job.id,
        code: response.dig(:data, 'code') }.to_json)
      render json: { msg: ['No fue posible consultar el estado RFCE en DGII. El comprobante no se retransmitió.'] }, status: :bad_gateway
      return
    end

    data = response[:data].with_indifferent_access
    fiscal_status = normalize_fiscal_status(data[:estado])
    if fiscal_status
      unless persist_manual_rfce_status(data, fiscal_status)
        render json: { msg: ['El trabajo cambió durante la consulta. Actualice el detalle antes de continuar.'] }, status: :conflict
        return
      end
      render json: { data: safe_job_data(@job.reload), msg: "DGII reporta el RFCE como #{data[:estado]}. No se retransmitió." }
    elsif rfce_in_process?(data[:estado])
      unless persist_manual_rfce_pending(data)
        render json: { msg: ['El trabajo cambió durante la consulta. Actualice el detalle antes de continuar.'] }, status: :conflict
        return
      end
      render json: { data: safe_job_data(@job.reload), msg: 'DGII encontró el RFCE y continúa validándolo. No se retransmitió.' }
    elsif rfce_not_found?(data[:estado])
      unless mark_rfce_not_found_for_review
        render json: { msg: ['El trabajo cambió durante la consulta. Actualice el detalle antes de continuar.'] }, status: :conflict
        return
      end
      render json: { data: safe_job_data(@job.reload), msg: 'La consulta oficial no encontró el RFCE. Revise el resultado antes de confirmar un reenvío.' }
    else
      Rails.logger.error({ event: 'dgii_manual_rfce_unrecognized_status', job_id: @job.id }.to_json)
      render json: { msg: ['DGII devolvió un estado RFCE no reconocido. El comprobante no se retransmitió.'] }, status: :bad_gateway
    end
  rescue Faraday::Error => error
    Rails.logger.error({ event: 'dgii_manual_rfce_lookup_error', job_id: @job.id, code: error.class.name }.to_json)
    render json: { msg: ['No fue posible consultar el estado RFCE en DGII. El comprobante no se retransmitió.'] }, status: :bad_gateway
  end

  def confirm_rfce_not_received
    response = consulta_estado_rfce(@job)
    unless response[:status].to_i.between?(200, 299) && response[:data].is_a?(Hash)
      render json: { msg: ['No fue posible confirmar el estado RFCE en DGII. El comprobante no se reencoló.'] }, status: :bad_gateway
      return
    end

    data = response[:data].with_indifferent_access
    fiscal_status = normalize_fiscal_status(data[:estado])
    if fiscal_status
      unless persist_manual_rfce_status(data, fiscal_status)
        render json: { msg: ['El trabajo cambió durante la consulta. Actualice el detalle antes de continuar.'] }, status: :conflict
        return
      end
      render json: { data: safe_job_data(@job.reload), msg: "DGII reporta el RFCE como #{data[:estado]}. No se reenvió." }
    elsif rfce_in_process?(data[:estado])
      unless persist_manual_rfce_pending(data)
        render json: { msg: ['El trabajo cambió durante la consulta. Actualice el detalle antes de continuar.'] }, status: :conflict
        return
      end
      render json: { data: safe_job_data(@job.reload), msg: 'DGII aún está procesando el RFCE. Se consultará luego; no se reenvió.' }
    elsif rfce_not_found?(data[:estado])
      requeue_rfce_after_confirmation
    else
      render json: { msg: ['DGII devolvió un estado RFCE no reconocido. El comprobante no se reencoló.'] }, status: :bad_gateway
    end
  rescue Faraday::Error => error
    Rails.logger.error({ event: 'dgii_manual_rfce_confirmation_error', job_id: @job.id, code: error.class.name }.to_json)
    render json: { msg: ['No fue posible confirmar el estado RFCE en DGII. El comprobante no se reencoló.'] }, status: :bad_gateway
  end

  def persist_manual_rfce_status(data, fiscal_status)
    now = Time.current
    sequence_status = data[:secuenciaUtilizada] == false && fiscal_status == 'rejected' ? 'unused' : 'used'
    label = { 'accepted' => 'Aceptado', 'accepted_conditional' => 'Aceptado Condicional', 'rejected' => 'Rechazado' }.fetch(fiscal_status)
    @job.with_lock do
      next false unless manual_rfce_lookup_available?(@job)

      @job.update!(status: fiscal_status, stage: 'resolved', fiscal_status: fiscal_status,
        sequence_status: sequence_status, next_attempt_at: nil, resolved_at: now,
        last_error_code: nil, last_error_message: nil, attempts: @job.attempts + 1, last_attempt_at: now,
        drive_archive_status: 'pending', drive_archive_next_attempt_at: now, drive_archive_last_error: nil)
      document_updates = { dgii_send_status: fiscal_status, dgii_fiscal_status: fiscal_status,
        dgii_sequence_status: sequence_status, dgii_contingency: false, is_aceptada: label,
        dgii_message: data[:estado].to_s }
      document_updates[:estado] = false if fiscal_status == 'rejected'
      @job.document&.update_columns(document_updates)
      create_manual_lookup_attempt(now, fiscal_status, nil, 'RFCE_STATUS_FOUND', "Consulta oficial DGII: #{data[:estado]}.")
      true
    end
  end

  def persist_manual_rfce_pending(data)
    now = Time.current
    @job.with_lock do
      next false unless manual_rfce_lookup_available?(@job)

      @job.update!(status: 'sent_pending_validation', stage: 'reconcile', sequence_status: 'used',
        next_attempt_at: 1.minute.from_now, reconciliation_attempts: 0, resolved_at: nil, last_error_code: 'RFCE_IN_PROCESS',
        last_error_message: 'DGII encontró el resumen y continúa validándolo.',
        attempts: @job.attempts + 1, last_attempt_at: now,
        drive_archive_status: 'pending', drive_archive_next_attempt_at: now, drive_archive_last_error: nil)
      @job.document&.update_columns(dgii_send_status: 'sent_pending_validation', dgii_sequence_status: 'used',
        is_aceptada: 'Pendiente', dgii_message: data[:estado].to_s)
      create_manual_lookup_attempt(now, 'sent_pending_validation', nil, 'RFCE_IN_PROCESS',
        'DGII encontró el resumen y continúa validándolo; no se retransmitió.')
      true
    end
  end

  def mark_rfce_not_found_for_review
    now = Time.current
    @job.with_lock do
      next false unless manual_rfce_lookup_available?(@job)

      @job.update!(status: 'needs_review', stage: 'resolved', sequence_status: 'unknown',
        next_attempt_at: nil, last_error_code: 'RFCE_NOT_FOUND',
        last_error_message: 'La consulta oficial de estado RFCE no encontró el comprobante.',
        attempts: @job.attempts + 1, last_attempt_at: now)
      @job.document&.update_columns(dgii_send_status: 'needs_review', dgii_sequence_status: 'unknown')
      create_manual_lookup_attempt(now, 'needs_review', nil, 'RFCE_NOT_FOUND',
        'La consulta oficial de estado RFCE no encontró el comprobante.')
      true
    end
  end

  def requeue_rfce_after_confirmation
    now = Time.current
    requeued = @job.with_lock do
      next false unless manual_retry_confirmation_available?(@job) && !(@job.lease_token.present? && @job.lease_expires_at&.future?)

      @job.update!(status: 'queued', stage: 'ready_to_transmit', sequence_status: 'reserved',
        track_id: nil, track_ids: [], next_attempt_at: now, reconciliation_attempts: 0,
        resolved_at: nil, last_error_code: 'MANUAL_RFCE_RETRY_AFTER_NOT_FOUND',
        last_error_message: "El usuario ##{current_user.id} confirmó el reenvío después de la consulta oficial RFCE sin encontrar el comprobante.",
        attempts: @job.attempts + 1, last_attempt_at: now)
      @job.document&.update_columns(dgii_send_status: 'queued', dgii_sequence_status: 'reserved', is_aceptada: 'Pendiente')
      create_manual_lookup_attempt(now, 'queued', nil, 'MANUAL_RFCE_RETRY_AFTER_NOT_FOUND',
        "Usuario ##{current_user.id} confirmó reenvío tras consulta oficial RFCE sin resultado.")
      true
    end

    if requeued
      Rails.logger.warn({ event: 'dgii_manual_rfce_retry_confirmed', job_id: @job.id, user_id: current_user.id }.to_json)
      render json: { data: safe_job_data(@job.reload), msg: 'La consulta oficial RFCE no encontró el comprobante. El mismo XML firmado se reencoló.' }
    else
      render json: { msg: ['El estado del trabajo cambió durante la consulta. Actualice el detalle antes de continuar.'] }, status: :conflict
    end
  end

  def rfce_not_found?(value)
    normalized = value.to_s.strip.downcase
    normalized.include?('no encontrado') || normalized.include?('no fue encontrado') ||
      normalized.include?('no fue encontrada') || normalized == 'not found'
  end

  def rfce_in_process?(value)
    %w[en proceso in process processing].include?(value.to_s.strip.downcase)
  end

  def normalize_fiscal_status(value)
    case value.to_s.downcase
    when 'aceptado', 'accepted' then 'accepted'
    when 'aceptado condicional', 'accepted conditional', 'accepted_conditional' then 'accepted_conditional'
    when 'rechazado', 'rejected' then 'rejected'
    end
  end

  def prepared_security_code(job)
    metadata = job.prepared_payload || {}
    qr_data = metadata['qrData'] || metadata[:qrData] || {}
    metadata['securityCode'] || metadata[:securityCode] || metadata['security_code'] || metadata[:security_code] ||
      qr_data['codigoseguridad'] || qr_data[:codigoseguridad]
  end
end
