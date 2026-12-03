class AddDgiiSendJobNotifications < ActiveRecord::Migration[7.2]
  def up
    execute <<~SQL
      CREATE FUNCTION notify_dgii_send_job_change() RETURNS trigger AS $$
      DECLARE operations_changed boolean;
      BEGIN
        IF TG_OP = 'INSERT' THEN
          operations_changed := true;
          PERFORM pg_notify('dgii_send_jobs_changes', json_build_object(
            'type', 'changed', 'job_id', NEW.id, 'operations_changed', operations_changed,
            'document_type', NEW.document_type, 'document_id', NEW.document_id,
            'status', NEW.status, 'fiscal_status', NEW.fiscal_status,
            'sequence_status', NEW.sequence_status,
            'dgii_message', CASE WHEN NEW.fiscal_status = 'rejected' THEN
              regexp_replace(left(COALESCE(NEW.last_error_message, 'DGII rechazó el comprobante.'), 1000), 'https?://[^[:space:]]+', '[endpoint]', 'gi')
            ELSE NULL END
          )::text);
        ELSIF ROW(
          OLD.status, OLD.stage, OLD.fiscal_status, OLD.sequence_status,
          OLD.customer_delivery_status, OLD.customer_delivery_started_at,
          OLD.customer_delivery_completed_at, OLD.drive_archive_status,
          OLD.drive_archive_attempts, OLD.drive_archive_next_attempt_at,
          OLD.drive_archive_completed_at, OLD.drive_archive_last_error,
          OLD.track_id, OLD.track_ids, OLD.attempts, OLD.reconciliation_attempts,
          OLD.next_attempt_at, OLD.last_attempt_at, OLD.last_error_code,
          OLD.last_error_message, OLD.resolved_at
        ) IS DISTINCT FROM ROW(
          NEW.status, NEW.stage, NEW.fiscal_status, NEW.sequence_status,
          NEW.customer_delivery_status, NEW.customer_delivery_started_at,
          NEW.customer_delivery_completed_at, NEW.drive_archive_status,
          NEW.drive_archive_attempts, NEW.drive_archive_next_attempt_at,
          NEW.drive_archive_completed_at, NEW.drive_archive_last_error,
          NEW.track_id, NEW.track_ids, NEW.attempts, NEW.reconciliation_attempts,
          NEW.next_attempt_at, NEW.last_attempt_at, NEW.last_error_code,
          NEW.last_error_message, NEW.resolved_at
        ) THEN
          operations_changed := OLD.status IS DISTINCT FROM NEW.status;
          PERFORM pg_notify('dgii_send_jobs_changes', json_build_object(
            'type', 'changed', 'job_id', NEW.id, 'operations_changed', operations_changed,
            'document_type', NEW.document_type, 'document_id', NEW.document_id,
            'status', NEW.status, 'fiscal_status', NEW.fiscal_status,
            'sequence_status', NEW.sequence_status,
            'dgii_message', CASE WHEN NEW.fiscal_status = 'rejected' THEN
              regexp_replace(left(COALESCE(NEW.last_error_message, 'DGII rechazó el comprobante.'), 1000), 'https?://[^[:space:]]+', '[endpoint]', 'gi')
            ELSE NULL END
          )::text);
        END IF;
        RETURN NEW;
      END;
      $$ LANGUAGE plpgsql;

      CREATE TRIGGER dgii_send_jobs_notify_change
      AFTER INSERT OR UPDATE ON dgii_send_jobs
      FOR EACH ROW EXECUTE FUNCTION notify_dgii_send_job_change();

      CREATE FUNCTION notify_dgii_worker_heartbeat() RETURNS trigger AS $$
      BEGIN
        IF OLD.paused IS DISTINCT FROM NEW.paused OR OLD.pause_reason IS DISTINCT FROM NEW.pause_reason THEN
          PERFORM pg_notify('dgii_send_jobs_changes', json_build_object('type', 'ready', 'operations_changed', true)::text);
        END IF;
        IF OLD.heartbeat_at IS DISTINCT FROM NEW.heartbeat_at THEN
          PERFORM pg_notify('dgii_send_jobs_changes', json_build_object(
            'type', 'heartbeat', 'heartbeat_at', NEW.heartbeat_at
          )::text);
        END IF;
        RETURN NEW;
      END;
      $$ LANGUAGE plpgsql;

      CREATE TRIGGER dgii_worker_heartbeat_notify
      AFTER UPDATE OF heartbeat_at, paused, pause_reason ON dgii_worker_controls
      FOR EACH ROW
      EXECUTE FUNCTION notify_dgii_worker_heartbeat();
    SQL
  end

  def down
    execute "DROP TRIGGER IF EXISTS dgii_worker_heartbeat_notify ON dgii_worker_controls"
    execute "DROP FUNCTION IF EXISTS notify_dgii_worker_heartbeat()"
    execute "DROP TRIGGER IF EXISTS dgii_send_jobs_notify_change ON dgii_send_jobs"
    execute "DROP FUNCTION IF EXISTS notify_dgii_send_job_change()"
  end
end
