class DgiiSendJob < ApplicationRecord
  STATUSES = %w[queued sending sent_pending_validation accepted accepted_conditional rejected unknown needs_review].freeze
  FISCAL_STATUSES = %w[accepted accepted_conditional rejected].freeze
  SEQUENCE_STATUSES = %w[reserved unused used unknown].freeze
  CUSTOMER_DELIVERY_STATUSES = %w[pending started completed not_applicable unknown].freeze
  DRIVE_ARCHIVE_STATUSES = %w[not_required pending processing uploaded failed].freeze
  BLOCKING_STATUSES = %w[queued sending sent_pending_validation unknown needs_review].freeze
  MANUAL_REVIEW_ERROR_CODES = %w[NOTE_BALANCE_REVERSAL_FAILED].freeze

  belongs_to :document, polymorphic: true
  has_many :attempt_records, class_name: 'DgiiSendJobAttempt', dependent: :delete_all

  def rfce?
    document_type == 'CabeceraFactura' &&
      (payload['TipoeCF'] || payload[:TipoeCF]).to_s == '32' &&
      (payload['total_factura'] || payload[:total_factura]).to_d < 250_000
  end

  def signed_xml
    decrypt_payload(signed_xml_ciphertext)
  end

  def signed_xml=(value)
    self.signed_xml_ciphertext = encrypt_payload(value)
  end

  def signed_extended_xml
    decrypt_payload(signed_extended_xml_ciphertext)
  end

  def signed_extended_xml=(value)
    self.signed_extended_xml_ciphertext = encrypt_payload(value)
  end

  validates :status, inclusion: { in: STATUSES }
  validates :sequence_status, inclusion: { in: SEQUENCE_STATUSES }
  validates :customer_delivery_status, inclusion: { in: CUSTOMER_DELIVERY_STATUSES }
  validates :drive_archive_status, inclusion: { in: DRIVE_ARCHIVE_STATUSES }
  validates :fiscal_status, inclusion: { in: FISCAL_STATUSES }, allow_nil: true

  scope :ready_for_processing, ->(now = Time.current) {
    retryable = ->(relation) {
      relation.where('last_error_code IS NULL OR last_error_code NOT IN (?)', MANUAL_REVIEW_ERROR_CODES)
    }
    oldest_blocking = retryable.call(DgiiSendJob.unscoped.where(status: BLOCKING_STATUSES))
      .order(:id).limit(1).select(:id)
    where(status: %w[queued sent_pending_validation unknown needs_review])
      .where('last_error_code IS NULL OR last_error_code NOT IN (?)', MANUAL_REVIEW_ERROR_CODES)
      .where(id: oldest_blocking)
      .where('next_attempt_at IS NULL OR next_attempt_at <= ?', now).order(:created_at)
  }

  def self.enqueue_for!(document, payload)
    encf = payload[:numero_comprobante] || payload['numero_comprobante']
    create_or_find_by!(document_type: document.class.name, document_id: document.id) do |job|
      job.payload = payload.merge("_dgii_environment" => ENV.fetch("DGII_ENV"))
      job.encf = encf
      job.status = 'queued'
      job.sequence_status = 'reserved'
      job.next_attempt_at = Time.current
    end
  end

  def self.claim_next!(lease_seconds: 150)
    transaction do
      job = ready_for_processing.lock('FOR UPDATE SKIP LOCKED').first
      return unless job

      token = SecureRandom.uuid
      stage = if %w[sent_pending_validation unknown needs_review].include?(job.status)
        'reconcile'
      elsif job.signed_xml_ciphertext.present?
        'ready_to_transmit'
      else
        'preparing'
      end
      job.update!(status: 'sending', lease_token: token,
        lease_expires_at: lease_seconds.seconds.from_now,
        stage: stage,
        attempts: job.attempts + 1,
        reconciliation_attempts: job.reconciliation_attempts + (stage == 'reconcile' ? 1 : 0),
        last_attempt_at: Time.current)
      job.attempt_records.create!(attempt_number: job.attempts, stage: stage, status: 'in_progress', started_at: Time.current)
      [job, token]
    end
  end

  def self.claim_next_drive_archive!(now = Time.current, lease_seconds: 300)
    transaction do
      job = where(drive_archive_status: %w[pending failed])
        .where('drive_archive_next_attempt_at IS NULL OR drive_archive_next_attempt_at <= ?', now)
        .where.not(signed_xml_ciphertext: nil)
        .order(:drive_archive_next_attempt_at, :id)
        .lock('FOR UPDATE SKIP LOCKED').first
      return unless job

      job.update!(drive_archive_status: 'processing', drive_archive_attempts: job.drive_archive_attempts + 1,
        drive_archive_started_at: now, drive_archive_next_attempt_at: lease_seconds.seconds.from_now)
      job
    end
  end

  def self.recover_expired_leases!
    now = Time.current
    where(status: 'sending').where('lease_expires_at IS NULL OR lease_expires_at <= ?', now).find_each do |job|
      job.with_lock do
        next unless job.status == 'sending' && (job.lease_expires_at.nil? || job.lease_expires_at <= now)

        transmitting = %w[transmitting direct_transmitting].include?(job.stage)
        reconciling = job.stage == 'reconcile'
        status = if transmitting || reconciling
          job.track_id.present? && !Array(job.track_ids).many? ? 'sent_pending_validation' : 'unknown'
        else
          'queued'
        end
        code = transmitting ? 'WORKER_LOST_DURING_TRANSMISSION' : 'WORKER_LOST'
        close_expired_attempts([job.id], status, code, 'Se recuperó el trabajo tras vencer el lease.', now)
        attrs = { status: status, stage: (transmitting || reconciling) ? 'reconcile' : 'preparing',
          next_attempt_at: 5.minutes.from_now, lease_token: nil, lease_expires_at: nil,
          last_error_code: code, last_error_message: 'Se recuperó el trabajo tras vencer el lease.' }
        attrs[:sequence_status] = job.track_id.present? ? 'used' : 'unknown' if transmitting
        job.update!(attrs)
        job.document&.update_columns(dgii_send_status: status,
          dgii_sequence_status: job.sequence_status)
      end
    end
  end

  def self.close_expired_attempts(job_ids, status, error_code, error_message, now)
    DgiiSendJobAttempt.where(dgii_send_job_id: job_ids, status: 'in_progress').update_all(
      status: status, error_code: error_code, error_message: error_message,
      finished_at: now, updated_at: now
    )
  end

  def fiscal_context_headers
    metadata = (prepared_payload || {}).with_indifferent_access
    qr = (metadata[:qrData] || {}).with_indifferent_access
    fiscal = (metadata[:fiscalContext] || {}).with_indifferent_access
    environment = fiscal[:environment].presence || qr[:env].presence || payload['_dgii_environment']
    issuer = fiscal[:issuer].presence || qr[:rncemisor].presence
    raise 'DGII_CONTEXT_MISSING' if environment.blank? || (signed_xml_ciphertext.present? && issuer.blank?)

    { 'X-DGII-Environment' => environment.to_s, 'X-DGII-Issuer' => issuer.to_s }
  end

  def with_active_lease!(token)
    with_lock do
      raise 'DGII_LEASE_LOST' unless lease_token == token && lease_expires_at.present? && lease_expires_at > Time.current
      yield
    end
  end

  def finish!(attributes)
    attempt_stage = attributes.delete(:attempt_stage)
    with_lock do
      return false unless lease_token == attributes.delete(:lease_token) && lease_expires_at.present? && lease_expires_at > Time.current

      attributes[:stage] ||= attributes[:status] == 'unknown' ? 'reconcile' : 'resolved'
      update!(attributes.merge(lease_token: nil, lease_expires_at: nil))
      yield if block_given?
      attempt_records.where(attempt_number: attempts, status: 'in_progress').update_all(
        status: attributes[:status],
        stage: attempt_stage || attributes[:stage],
        fiscal_status: attributes[:fiscal_status],
        track_id: attributes[:track_id],
        error_code: attributes[:last_error_code],
        error_message: attributes[:last_error_message],
        finished_at: Time.current,
        updated_at: Time.current
      )
    end
    true
  end

  private

  def encrypt_payload(value)
    return if value.blank?
    payload_encryptor.encrypt_and_sign(value)
  end

  def decrypt_payload(value)
    return if value.blank?
    payload_encryptor.decrypt_and_verify(value)
  end

  def payload_encryptor
    key = Rails.application.key_generator.generate_key('dgii-send-job-xml', 32)
    ActiveSupport::MessageEncryptor.new(key, cipher: 'aes-256-gcm')
  end
end
