class DgiiWorkerControl < ApplicationRecord
  self.primary_key = :id

  CONTINGENCY_IDLE_WINDOW = 10.minutes
  TERMINAL_SEND_STATUSES = %w[accepted accepted_conditional rejected].freeze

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

  def self.reserve_creation_job!(document, payload)
    control = current
    control.with_lock do
      now = Time.current
      snapshot = fresh_dgii_service_status_snapshot(now)
      service_available = DgiiServiceStatus.environment_available?(snapshot, ENV['DGII_ENV'])
      has_backlog = DgiiSendJob.where.not(status: TERMINAL_SEND_STATUSES).exists?
      if has_backlog || control.paused?
        control.update!(dgii_contingency_mode: true, dgii_queue_drained_at: nil)
        has_backlog = true
      elsif control.dgii_contingency_mode
        control.update!(dgii_queue_drained_at: now) if control.dgii_queue_drained_at.nil?
        contingency_window_active = control.dgii_queue_drained_at > CONTINGENCY_IDLE_WINDOW.ago
        if contingency_window_active || !service_available
          control.update!(dgii_contingency_mode: true)
          has_backlog = true
        else
          control.update!(dgii_contingency_mode: false, dgii_queue_drained_at: nil)
        end
      elsif !service_available
        control.update!(dgii_contingency_mode: true, dgii_queue_drained_at: nil)
        has_backlog = true
      end

      job = DgiiSendJob.enqueue_for!(document, payload)
      if has_backlog
        token = SecureRandom.uuid
        attempt_number = job.attempts + 1
        job.update!(status: 'sending', stage: 'preparing', attempts: attempt_number,
          last_attempt_at: now, next_attempt_at: nil, sequence_status: 'reserved',
          lease_token: token, lease_expires_at: 5.minutes.from_now)
        job.attempt_records.create!(attempt_number: attempt_number, stage: 'preparing',
          status: 'in_progress', started_at: now)
        document.update_columns(dgii_send_status: 'sending', dgii_fiscal_status: nil,
          dgii_sequence_status: 'reserved', dgii_contingency: true,
          is_aceptada: 'Pendiente', dgii_message: nil)
        [:contingency_prepare, job]
      else
        token = SecureRandom.uuid
        job.update!(status: 'sending', stage: 'direct_preparing', attempts: 1,
          last_attempt_at: now, lease_token: token, lease_expires_at: 5.minutes.from_now,
          next_attempt_at: nil)
        job.attempt_records.create!(attempt_number: 1, stage: 'direct_preparing',
          status: 'in_progress', started_at: now)
        document.update_columns(dgii_send_status: 'sending', dgii_fiscal_status: nil,
          dgii_sequence_status: 'reserved', dgii_contingency: false,
          is_aceptada: 'Pendiente', dgii_message: nil)
        [:direct, job]
      end
    end
  end

  def self.sync_contingency_mode_with_queue!
    control = current
    control.with_lock do
      pending = DgiiSendJob.where(status: DgiiSendJob::BLOCKING_STATUSES)
      if pending.where.not(stage: %w[direct_preparing direct_transmitting]).exists?
        if !control.dgii_contingency_mode || control.dgii_queue_drained_at.present?
          control.update!(dgii_contingency_mode: true, dgii_queue_drained_at: nil)
        end
      elsif control.dgii_contingency_mode && control.dgii_queue_drained_at.nil? && !pending.exists?
        control.update!(dgii_queue_drained_at: Time.current)
      end
    end
  end

  def self.operations_snapshot
    control = current
    counts = DgiiSendJob.group(:status).count
    oldest = DgiiSendJob.where(status: %w[queued sending sent_pending_validation unknown needs_review]).minimum(:created_at)
    duration_sql = 'EXTRACT(EPOCH FROM (finished_at - transmission_started_at)) * 1000.0'
    duration_scope = DgiiSendJobAttempt.where.not(transmission_started_at: nil).where.not(finished_at: nil)
      .where('finished_at >= ?', 24.hours.ago)
    p95 = duration_scope.pick(Arel.sql("percentile_cont(0.95) WITHIN GROUP (ORDER BY #{duration_sql})"))
    p99 = duration_scope.pick(Arel.sql("percentile_cont(0.99) WITHIN GROUP (ORDER BY #{duration_sql})"))
    {
      paused: control.paused,
      pause_reason: control.pause_reason,
      heartbeat_at: control.heartbeat_at,
      worker_alive: (control.heartbeat_at.present? && control.heartbeat_at > 2.minutes.ago),
      contingency_mode: control.dgii_contingency_mode,
      queue_drained_at: control.dgii_queue_drained_at,
      backlog_count: counts.values_at('queued', 'sending', 'sent_pending_validation', 'unknown', 'needs_review').compact.sum,
      status_counts: counts,
      oldest_pending_at: oldest,
      oldest_pending_age_seconds: oldest ? (Time.current - oldest).to_i : nil,
      transmission_duration_p95_ms_24h: p95&.to_f&.round,
      transmission_duration_p99_ms_24h: p99&.to_f&.round
    }
  end
end
