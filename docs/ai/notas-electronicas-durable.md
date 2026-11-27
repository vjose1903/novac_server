# Creación durable de notas electrónicas

La creación de notas electrónicas mantiene separada la emisión fiscal de los efectos locales sobre facturas, balances e inventario. Rails no mantiene el lock del ledger durante llamadas de red.

## Estados en `inventario_idempotency_requests.response_payload.state`

- `prepared`: nota, aplicaciones y detalles ya están guardados; no se ha iniciado el envío a DGII.
- `submitted`: el envío a DGII pudo iniciarse. Un reintento inspecciona la respuesta estructurada durable; si existe aceptación, promueve la receipt a `accepted_pending_apply`; si existe rechazo fiscal definitivo, la marca `failed`; sin evidencia durable bloquea el reenvío.
- `retrying`: DGII confirmó que el e-NCF anterior fue consumido y el sistema está reservando el siguiente. El receipt guarda si esa reserva quedó confirmada; el mismo POST puede terminar la reserva sin volver a enviar el e-NCF anterior.
- `accepted_pending_apply`: DGII confirmó aceptación y esa respuesta se guardó durablemente; faltan o se están completando los efectos locales.
- `succeeded`: aceptación DGII y efectos locales finalizaron en una misma transacción.
- `failed`: rechazo definitivo o error anterior al envío. Los rechazos con secuencia consumida conservan la nota rechazada y no generan efectos locales.
- `uncertain`: no se puede confirmar el resultado fiscal. La nota queda bloqueada; el sistema no la reenvía ni la considera aplicada.

Una repetición con la misma clave e identidad de solicitud reanuda `prepared`, la reserva interna `retrying` o `accepted_pending_apply`; jamás reenvía desde `submitted` o `uncertain`. Para `submitted` solo recupera una respuesta estructurada durable en la receipt (o una aceptación ya guardada en la nota). La etiqueta `is_aceptada=Rechazado` por sí sola no es evidencia de rechazo definitivo; sin respuesta fiscal durable, la solicitud queda bloqueada y requiere confirmación manual.

## Orden de efectos

1. Bajo el lock del ledger, validar que nota, aplicaciones y detalles cuadren a centavos, validar el límite acumulado de créditos, guardar la nota con `estado=false`, persistir detalles, reservar la secuencia y cambiar la receipt a `prepared`.
2. Marcar la receipt `submitted` y llamar a DGII sin lock global. Un callback de `DGII_MANAGER.send` guarda la respuesta estructurada en `response_payload.dgii_response` antes del `save!` de la nota; si el proceso cae después, el mismo POST reconcilia esa evidencia. Si se confirma aceptación, persistir `accepted_pending_apply` antes de intentar efectos contables locales.
3. Solo para una nota aceptada, una transacción con lock vuelve a cargar nota/receipt, aplica balances e inventario, determina si las facturas quedan inactivas por crédito completo y marca la receipt `succeeded`. Si esta transacción falla, se revierte por completo y la receipt aceptada queda disponible para reanudar sin llamar otra vez a DGII.

Notas `prepared`, `submitted`, `retrying`, `accepted_pending_apply` o `uncertain` cuentan como reserva al validar el techo de crédito de las facturas. Las notas rechazadas no cuentan. La conciliación suma cada aplicación una sola vez.

La secuencia se reserva antes de enviar para impedir que otra solicitud use el mismo e-NCF mientras DGII responde. Si DGII rechaza sin consumir la secuencia, puede quedar un salto de secuencia; la aplicación prioriza no reutilizar un e-NCF que pudo haberse recibido. Si DGII confirma que consumió el e-NCF y se intenta otra secuencia, esta se reserva de forma durable antes del nuevo envío.

La receipt JSON conserva la respuesta DGII necesaria para completar `accepted_pending_apply`; no se requiere migración ni endpoint adicional. `prepared` se puede enviar de forma segura una vez porque aún no se inició una llamada DGII. `submitted` o `uncertain` sin evidencia fiscal durable no pueden reconciliarse automáticamente porque el servicio actual no expone consulta de estado; requieren revisión manual antes de cambiar su estado.
