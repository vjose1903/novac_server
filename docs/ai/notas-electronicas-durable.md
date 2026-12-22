# Creación durable de notas electrónicas

La creación de notas electrónicas mantiene separada la emisión fiscal de los efectos locales sobre facturas, balances e inventario. Rails no mantiene el lock del ledger durante llamadas de red.

## Estados en `inventario_idempotency_requests.response_payload.state`

- `prepared`: nota, aplicaciones y detalles ya están guardados; no se ha iniciado el envío a DGII.
- `submitted`: el envío a DGII pudo iniciarse. Un reintento inspecciona la respuesta estructurada durable; si existe aceptación, promueve la receipt a `accepted_pending_apply`; si existe rechazo fiscal definitivo, la marca `failed`; sin evidencia durable bloquea el reenvío.
- `retrying`: DGII confirmó que el e-NCF anterior fue consumido y el sistema está reservando el siguiente. El receipt guarda si esa reserva quedó confirmada; el mismo POST puede terminar la reserva sin volver a enviar el e-NCF anterior. Si el envío original y un replay compiten, ambos usan compare-and-set del estado/`dgii_attempt`; solo uno reclama `retrying` y solo uno puede reclamar el nuevo envío.
- `accepted_pending_apply`: DGII confirmó aceptación y esa respuesta se guardó durablemente; faltan o se están completando los efectos locales.
- `succeeded`: aceptación DGII y efectos locales finalizaron en una misma transacción.
- `failed`: rechazo definitivo o error anterior al envío. Los rechazos con secuencia consumida conservan la nota rechazada y no generan efectos locales.
- `uncertain`: no se puede confirmar el resultado fiscal. La nota queda bloqueada; el sistema no la reenvía ni la considera aplicada.

Una repetición con la misma clave e identidad de solicitud reanuda `prepared`, la reserva interna `retrying` o `accepted_pending_apply`; jamás reenvía desde `submitted` o `uncertain`. `prepared` significa que el envío aún no se inició y se puede reclamar de forma atómica una sola vez. Para `submitted` solo recupera una respuesta estructurada durable en la receipt (o una aceptación ya guardada en la nota). Si esa respuesta confirma secuencia consumida, el replay puede reclamar el siguiente número y reanudar `retrying`. Cada envío lleva un contador `dgii_attempt`; callbacks y respuestas tardías solo pueden cambiar la receipt/nota si aún poseen el intento vigente. La etiqueta `is_aceptada=Rechazado` por sí sola no es evidencia de rechazo definitivo; sin respuesta fiscal durable, la solicitud queda bloqueada y requiere confirmación manual.

## Orden de efectos

1. Bajo el lock del ledger, validar que nota, aplicaciones y detalles cuadren a centavos, validar el límite acumulado de créditos, guardar la nota con `estado=false`, persistir detalles, reservar la secuencia y cambiar la receipt a `prepared`.
2. Marcar la receipt `submitted` y llamar a DGII sin lock global. Para esta ruta durable, `DGII_MANAGER.send` delega el guardado al callback: este verifica bajo lock que el intento siga vigente y persiste la nota junto con `response_payload.dgii_response` en la misma transacción. El manager no hace un `save!` posterior con un objeto posiblemente obsoleto. Si el proceso cae antes del commit del callback, no se guarda ni la nota ni la evidencia; la receipt sigue `submitted` y no se reenvía automáticamente sin evidencia. Si el callback confirma aceptación, persistir `accepted_pending_apply` antes de intentar efectos contables locales.
3. Solo para una nota aceptada, una transacción con lock vuelve a cargar nota/receipt, aplica balances e inventario, determina si las facturas quedan inactivas por crédito completo y marca la receipt `succeeded`. Si esta transacción falla, se revierte por completo y la receipt aceptada queda disponible para reanudar sin llamar otra vez a DGII.

Al procesar un rechazo definitivo, el worker revierte balances locales únicamente si la nota estaba activa (`estado=true`), lo que identifica el flujo previo que aplicaba efectos antes del envío. Las notas de la ruta durable se guardan inactivas y no han aplicado esos efectos; se mantienen así sin ejecutar una reversa. En ambos casos queda guardado el estado fiscal rechazado. Si falla la reversa de una nota legacy activa, el worker conserva sus efectos y estado económico, registra el rechazo fiscal y deja el job como `needs_review` con `NOTE_BALANCE_REVERSAL_FAILED`; no marca la compensación como resuelta ni lo vuelve a reclamar automáticamente. El job estacionado no bloquea el envío de los demás documentos, pero el documento permanece bloqueado hasta una resolución explícita. Este tratamiento no anula la nota ni genera una nota de crédito.

Notas `prepared`, `submitted`, `retrying`, `accepted_pending_apply` o `uncertain` cuentan como reserva al validar el techo de crédito de las facturas. Las notas rechazadas no cuentan. La conciliación suma cada aplicación una sola vez.

La secuencia se reserva antes de enviar para impedir que otra solicitud use el mismo e-NCF mientras DGII responde. Si DGII rechaza sin consumir la secuencia, puede quedar un salto de secuencia; la aplicación prioriza no reutilizar un e-NCF que pudo haberse recibido. Si DGII confirma que consumió el e-NCF y se intenta otra secuencia, esta se reserva de forma durable antes del nuevo envío.

La receipt JSON conserva la respuesta DGII necesaria para completar `accepted_pending_apply`; no se requiere migración ni endpoint adicional. `prepared` se puede enviar de forma segura una vez porque aún no se inició una llamada DGII. `submitted` o `uncertain` sin evidencia fiscal durable no pueden reconciliarse automáticamente porque el servicio actual no expone consulta de estado; requieren revisión manual antes de cambiar su estado. La persistencia atómica del callback evita un guardado tardío del manager después de liberar el lock; si la respuesta se recibió pero no pudo confirmarse el commit conjunto, la operación permanece conservadora y no se reenvía.

## Límite contable de documentos electrónicos

Con contabilidad activa, la venta electrónica local a crédito puede usar el circuito descrito en [reconocimiento de ventas electrónicas](reconocimiento-ventas-electronicas.md). El reemplazo y las variantes fuera de ese alcance se bloquean antes de registrar o transmitir. Las notas de crédito locales admiten el alcance y la política explícita de [su circuito](nota-credito-electronica-local.md); las demás notas locales siguen bloqueadas. La nota de crédito FX conserva sus controles y su gate específico. Sin contabilidad se mantiene el flujo existente.

## Autorización de anulación local

`POST /notas/anular_nota/:id` exige sesión en todos los entornos. El controlador carga la nota usando el ID de ruta; el ID del payload no puede cambiar el recurso autorizado. Según el tipo, exige la acción `cancelar_nota` dentro del permiso `nota_credito` o `nota_debito`, consultando `roles_permisos_acciones` con sus relaciones `permiso_accion`, `permiso` y `accion`. Responde 401 sin sesión, 404 si el ID no existe y 403 si el tipo no corresponde a una nota autorizable o falta el permiso. No acepta identidad del actor desde el payload: el modelo mantiene como fuente al usuario autenticado de la petición. La validación de sesión/permiso es independiente de las reglas contables/fiscales que luego pueden rechazar la anulación.
