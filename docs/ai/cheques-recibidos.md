# Cheques recibidos locales

El circuito requiere contabilidad activa, una política publicada y el gate `NOVAC_CHEQUES_RECIBIDOS_HABILITADOS=true`. Sin el gate no se habilita la captura contable de cheques. El gate se mantiene cerrado hasta la activación autorizada. La política tiene vigencia, motivo, actor y una cuenta auxiliar real de activo sin vínculo bancario. La línea `Cheque` de la plantilla publicada `recibo_ingreso` debe usar esa misma cuenta; el recibo se rechaza si no coincide.

* `GET/POST /configuracion_cheques_recibidos`: consultar/publicar versiones con permisos `configuracion_cheques_recibidos` (`read_one`/`create`). POST: `configuracion_cheques_recibidos: { vigente_desde, motivo, cuenta_transitoria_id }`. Las versiones publicadas son inmutables.
* `GET /recibos_ingresos/cheques_recibidos_capacidad`: informa capacidad con permiso de recibo.
* Al crear un recibo, enviar `cheques_recibidos: [{ metodo_pago_indice: 0, numero, banco, fecha_cheque }]`. Se admite un único cheque por el total del recibo local. La fecha no puede ser posterior al recibo. No se admiten pagos mixtos ni FX en este circuito.
* `GET /recibos_ingresos/:id/cheques_recibidos`: consulta la evidencia histórica. La identidad del cheque, moneda, cuenta y línea del asiento quedan fijadas al registrar el cobro.
* La consulta de liquidación de depósitos devuelve `opciones.cheques_recibidos_vinculables`. Para liquidar un depósito de cobro vinculado, enviar `cheque_recibido_id` (y opcionalmente `recibo_ingreso_id`); no enviar un tender FX ni una cuenta manual. Se exige la moneda histórica, el importe completo y un banco destino distinto.
* La liquidación reclasifica la cuenta transitoria al banco. Ante rechazo, se debe revertir primero la liquidación y luego el recibo mediante los flujos autorizados, conservando el motivo y los asientos inversos. No existe una anulación automática por informar un rechazo.

No se realizan gestiones bancarias externas. La elección de la cuenta transitoria y la publicación de la política corresponden al responsable contable.
