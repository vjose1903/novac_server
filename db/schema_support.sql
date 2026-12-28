-- Funciones y triggers que el volcado Ruby de Rails no representa.
CREATE OR REPLACE FUNCTION notify_dgii_send_job_change() RETURNS trigger AS $$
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

CREATE OR REPLACE FUNCTION notify_dgii_worker_heartbeat() RETURNS trigger AS $$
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

CREATE OR REPLACE FUNCTION rechazar_mutacion_atestacion_monetaria_deposito() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'atestaciones_monetarias_depositos es append-only';
END;
$$ LANGUAGE plpgsql;
 
CREATE TRIGGER atestacion_monetaria_deposito_append_only
BEFORE UPDATE OR DELETE ON atestaciones_monetarias_depositos
FOR EACH ROW EXECUTE FUNCTION rechazar_mutacion_atestacion_monetaria_deposito();

CREATE OR REPLACE FUNCTION proteger_intento_reproceso_contable() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La evidencia de reproceso es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER intentos_reproceso_contable_inmutable
BEFORE UPDATE OR DELETE ON intentos_reproceso_contable
FOR EACH ROW EXECUTE FUNCTION proteger_intento_reproceso_contable();

CREATE OR REPLACE FUNCTION proteger_solicitud_contable_pendiente() RETURNS trigger AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'La solicitud contable es inmutable'; END IF;
  IF OLD.estado <> 'pendiente' OR NEW.estado <> 'resuelta' OR NEW.resuelta_at IS NULL OR
    (NEW.tipo_origen = 'venta' AND (NEW.cabecera_factura_id IS NULL OR NEW.recibos_ingreso_id IS NOT NULL)) OR
    (NEW.tipo_origen = 'recibo' AND (NEW.recibos_ingreso_id IS NULL OR NEW.cabecera_factura_id IS NOT NULL)) OR
    (to_jsonb(NEW) - ARRAY['estado','cabecera_factura_id','recibos_ingreso_id','resuelta_at','ultimo_error','updated_at']) IS DISTINCT FROM
    (to_jsonb(OLD) - ARRAY['estado','cabecera_factura_id','recibos_ingreso_id','resuelta_at','ultimo_error','updated_at']) THEN
    RAISE EXCEPTION 'La identidad de la solicitud contable es inmutable';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER solicitud_contable_pendiente_inmutable BEFORE UPDATE OR DELETE ON solicitudes_contables_pendientes
FOR EACH ROW EXECUTE FUNCTION proteger_solicitud_contable_pendiente();

CREATE OR REPLACE FUNCTION proteger_diferencia_cuadre_caja() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La evidencia contable de caja es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER diferencia_cuadre_caja_inmutable BEFORE UPDATE OR DELETE ON diferencias_cuadre_caja
FOR EACH ROW EXECUTE FUNCTION proteger_diferencia_cuadre_caja();

CREATE OR REPLACE FUNCTION proteger_pago_suplidor_local_mixto() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La evidencia del pago mixto es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER pago_suplidor_local_mixto_inmutable BEFORE UPDATE OR DELETE ON pagos_suplidor_local_mixto
FOR EACH ROW EXECUTE FUNCTION proteger_pago_suplidor_local_mixto();

CREATE OR REPLACE FUNCTION proteger_liquidacion_tarjeta() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La evidencia de liquidación de tarjeta es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER liquidacion_tarjeta_inmutable BEFORE UPDATE OR DELETE ON liquidaciones_tarjetas
FOR EACH ROW EXECUTE FUNCTION proteger_liquidacion_tarjeta();
CREATE TRIGGER reversion_liquidacion_tarjeta_inmutable BEFORE UPDATE OR DELETE ON reversiones_liquidaciones_tarjetas
FOR EACH ROW EXECUTE FUNCTION proteger_liquidacion_tarjeta();

CREATE OR REPLACE FUNCTION proteger_anticipo_contable() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'Los anticipos contables y sus movimientos son inmutables';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER anticipo_contable_inmutable BEFORE UPDATE OR DELETE ON anticipos_contables
FOR EACH ROW EXECUTE FUNCTION proteger_anticipo_contable();
CREATE TRIGGER aplicacion_anticipo_contable_inmutable BEFORE UPDATE OR DELETE ON aplicaciones_anticipos_contables
FOR EACH ROW EXECUTE FUNCTION proteger_anticipo_contable();
CREATE TRIGGER devolucion_anticipo_contable_inmutable BEFORE UPDATE OR DELETE ON devoluciones_anticipos_contables
FOR EACH ROW EXECUTE FUNCTION proteger_anticipo_contable();
CREATE TRIGGER reversion_anticipo_contable_inmutable BEFORE UPDATE OR DELETE ON reversiones_anticipos_contables
FOR EACH ROW EXECUTE FUNCTION proteger_anticipo_contable();

CREATE OR REPLACE FUNCTION proteger_retencion_aplicada_contable() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'Las retenciones aplicadas y sus reversas son inmutables';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER retencion_aplicada_inmutable BEFORE UPDATE OR DELETE ON retenciones_aplicadas_contables
FOR EACH ROW EXECUTE FUNCTION proteger_retencion_aplicada_contable();
CREATE TRIGGER reversion_retencion_aplicada_inmutable BEFORE UPDATE OR DELETE ON reversiones_retenciones_aplicadas_contables
FOR EACH ROW EXECUTE FUNCTION proteger_retencion_aplicada_contable();

CREATE OR REPLACE FUNCTION proteger_ajuste_cobro_contable() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'Los ajustes de cobro y sus reversas son inmutables';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER ajuste_cobro_contable_inmutable BEFORE UPDATE OR DELETE ON ajustes_cobros_contables
FOR EACH ROW EXECUTE FUNCTION proteger_ajuste_cobro_contable();
CREATE TRIGGER reversion_ajuste_cobro_contable_inmutable BEFORE UPDATE OR DELETE ON reversiones_ajustes_cobros_contables
FOR EACH ROW EXECUTE FUNCTION proteger_ajuste_cobro_contable();

CREATE OR REPLACE FUNCTION proteger_aplicacion_nc_compra_local() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La aplicación local de nota de compra es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER aplicacion_nc_compra_local_inmutable BEFORE UPDATE OR DELETE ON aplicaciones_notas_credito_compra_locales
FOR EACH ROW EXECUTE FUNCTION proteger_aplicacion_nc_compra_local();

CREATE OR REPLACE FUNCTION proteger_politica_ultimo_costo() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La política de último costo publicada es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER politica_ultimo_costo_inmutable BEFORE UPDATE OR DELETE ON politicas_ultimo_costo
  FOR EACH ROW EXECUTE FUNCTION proteger_politica_ultimo_costo();
CREATE OR REPLACE FUNCTION proteger_evidencia_ultimo_costo() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La evidencia de último costo es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER evidencia_ultimo_costo_inmutable BEFORE UPDATE OR DELETE ON evidencias_ultimo_costo
  FOR EACH ROW EXECUTE FUNCTION proteger_evidencia_ultimo_costo();

CREATE OR REPLACE FUNCTION proteger_cheque_recibido_historico() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La evidencia de cheque recibido es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER configuracion_cheque_inmutable BEFORE UPDATE OR DELETE ON configuraciones_cheques_recibidos
  FOR EACH ROW EXECUTE FUNCTION proteger_cheque_recibido_historico();
CREATE TRIGGER cheque_recibido_inmutable BEFORE UPDATE OR DELETE ON cheques_recibidos
  FOR EACH ROW EXECUTE FUNCTION proteger_cheque_recibido_historico();
CREATE TRIGGER rechazo_cheque_inmutable BEFORE UPDATE OR DELETE ON rechazos_cheques_recibidos
  FOR EACH ROW EXECUTE FUNCTION proteger_cheque_recibido_historico();
CREATE OR REPLACE FUNCTION proteger_cargo_bancario() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'La identificación de cargo bancario es inmutable';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER cargo_bancario_inmutable BEFORE UPDATE OR DELETE ON identificaciones_cargos_bancarios
  FOR EACH ROW EXECUTE FUNCTION proteger_cargo_bancario();
