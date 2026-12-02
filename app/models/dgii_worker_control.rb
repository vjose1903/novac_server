class DgiiWorkerControl < ApplicationRecord
  CIRCUIT_THRESHOLD = 5
  CIRCUIT_WINDOW = 25.minutes
  CIRCUIT_COOLDOWN = 10.minutes

  def self.store_dgii_service_status_snapshot!(snapshot)
    return false unless column_names.include?('dgii_service_status_snapshot')

    control = current
    control.with_lock do
      previous = control.dgii_service_status_snapshot
      previous_at = (Time.iso8601(previous['checked_at'].to_s) rescue nil) if previous.is_a?(Hash)
      checked_at = Time.iso8601(snapshot[:checked_at].to_s)
      next false if previous_at && previous_at > checked_at && previous_at <= Time.current + 30.seconds

      control.update_column(:dgii_service_status_snapshot, snapshot)
    end
  end

  def self.fresh_dgii_service_status_snapshot(now = Time.current, max_age: nil)
    return unless column_names.include?('dgii_service_status_snapshot')

    snapshot = where(id: 1).pick(:dgii_service_status_snapshot)
    return unless snapshot.is_a?(Hash)

    checked_at = Time.iso8601(snapshot['checked_at'].to_s)
    max_age ||= [DgiiServiceStatusPoller::POLL_INTERVAL_SECONDS * 2, 120].max.seconds
    return if checked_at < now - max_age || checked_at > now + 30.seconds

    snapshot.with_indifferent_access
  rescue ArgumentError, TypeError
    nil
  end

  def self.current
    find_or_create_by!(id: 1)
  end

  def self.paused?
    current.paused?
  end

  def self.pause!(reason = nil)
    current.update!(paused: true, pause_reason: reason.to_s.strip.presence || 'Pausa operativa')
  end

  def self.resume!
    current.update!(paused: false, pause_reason: nil)
  end

  def self.reactivate_transmissions!
    control = current
    control.with_lock do
      now = Time.current
      next nil unless control.circuit_open_until.present? && control.circuit_open_until > now

      control.update!(circuit_failures: 0, circuit_failure_since: nil, circuit_open_until: nil)
      DgiiSendJob.where(status: 'queued', last_error_code: 'DGII_CIRCUIT_OPEN')
        .where('lease_token IS NULL OR lease_expires_at <= ?', now)
        .update_all(next_attempt_at: now, last_error_code: nil, last_error_message: nil, updated_at: now)
    end
  end

  def self.heartbeat!
    control = current
    return if control.heartbeat_at && control.heartbeat_at > 30.seconds.ago

    control.update_column(:heartbeat_at, Time.current)
  end

  # Read the pause switch and refresh the heartbeat from one row load per
  # polling cycle, avoiding a second SELECT while the worker is idle.
  def self.heartbeat_and_paused?
    control = current
    control.update_column(:heartbeat_at, Time.current) if control.heartbeat_at.blank? || control.heartbeat_at <= 30.seconds.ago
    control.paused?
  end

  def self.transmission_allowed?
    control = current
    control.circuit_open_until.blank? || control.circuit_open_until <= Time.current
  end

  def self.circuit_open_until
    current.circuit_open_until
  end

  def self.record_transmission_success!
    current.update!(circuit_failures: 0, circuit_failure_since: nil, circuit_open_until: nil)
  end

  def self.record_transmission_failure!
    control = current
    control.with_lock do
      if (control.circuit_open_until.present? && control.circuit_open_until <= Time.current) ||
          control.circuit_failure_since.blank? || control.circuit_failure_since < CIRCUIT_WINDOW.ago
        control.circuit_failures = 0
        control.circuit_failure_since = Time.current
      end
      control.circuit_failures += 1
      control.circuit_open_until = CIRCUIT_COOLDOWN.from_now if control.circuit_failures >= CIRCUIT_THRESHOLD
      control.save!
    end
  end

  def self.operations_snapshot
    control = current
    counts = DgiiSendJob.group(:status).count
    oldest = DgiiSendJob.where(status: %w[queued sending sent_pending_validation unknown needs_review]).minimum(:created_at)
    duration_sql = 'EXTRACT(EPOCH FROM (finished_at - transmission_started_at)) * 1000.0'
    duration_scope = DgiiSendJobAttempt.where.not(transmission_started_at: nil, finished_at: nil)
      .where('finished_at >= ?', 24.hours.ago)
    p95 = duration_scope.pick(Arel.sql("percentile_cont(0.95) WITHIN GROUP (ORDER BY #{duration_sql})"))
    p99 = duration_scope.pick(Arel.sql("percentile_cont(0.99) WITHIN GROUP (ORDER BY #{duration_sql})"))
    {
      paused: control.paused,
      pause_reason: control.pause_reason,
      heartbeat_at: control.heartbeat_at,
      worker_alive: (control.heartbeat_at.present? && control.heartbeat_at > 2.minutes.ago) ||
        DgiiSendJob.where(status: 'sending').where('lease_expires_at > ?', Time.current).exists?,
      circuit_open: control.circuit_open_until.present? && control.circuit_open_until > Time.current,
      circuit_open_until: control.circuit_open_until,
      circuit_failures: control.circuit_failures,
      force_retry_count: DgiiSendJob.where(status: 'queued', stage: 'ready_to_transmit',
        fiscal_status: nil, sequence_status: 'reserved', last_error_code: %w[RFCE_NOT_FOUND TRACK_ID_NOT_FOUND])
        .where.not(signed_xml_ciphertext: [nil, '']).where('next_attempt_at > ?', Time.current)
        .where('lease_token IS NULL OR lease_expires_at <= ?', Time.current).count,
      retryable_count: DgiiSendJob.where(status: 'needs_review', fiscal_status: nil, sequence_status: 'reserved')
        .where(track_id: [nil, '']).where("signed_xml_ciphertext IS NULL OR signed_xml_ciphertext = '' OR last_error_code = ?", 'DGII_TRANSMISSION_NOT_STARTED').count,
      review_count: counts['needs_review'].to_i,
      backlog_count: counts.values_at('queued', 'sending', 'sent_pending_validation', 'unknown', 'needs_review').compact.sum,
      status_counts: counts,
      oldest_pending_at: oldest,
      oldest_pending_age_seconds: oldest ? (Time.current - oldest).to_i : nil,
      transmission_duration_p95_ms_24h: p95&.to_f&.round,
      transmission_duration_p99_ms_24h: p99&.to_f&.round
    }
  end
end
