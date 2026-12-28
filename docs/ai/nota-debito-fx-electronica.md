# Nota de débito electrónica FX

Admite una venta a crédito sin conduces, cobros, anticipos ni retenciones aplicados, con CxC y asiento históricos verificables. Solo ajuste monetario de una línea sin movimiento físico. La tasa es la de la factura; el asiento y la partida CxC se registran al confirmar aceptación fiscal definitiva. Rechazo no aplica efectos; estado incierto o condicional conserva la reserva y se consulta sin retransmitir. La anulación local de notas electrónicas sigue bloqueada.

El permiso `configuracion_reconocimiento_notas_debito_fx` permite consultar y publicar versiones mediante `/configuraciones_reconocimiento_notas_debito_fx`. El POST requiere `configuracion_reconocimiento_nota_debito_fx` con vigencia, motivo, reconocimiento `al_aceptar_dgii`, fecha contable `fecha_documento`, inventario `sin_movimiento`, tasa `historica_factura`, representación `una_unidad_ajuste` y referencia `evidencia_autorizacion_fiscal`. La autorización se verifica humanamente; el sistema no certifica su validez fiscal. La unidad fiscal representa el ajuste monetario, no una unidad de inventario.

El gate `NOVAC_NOTAS_DEBITO_FX_ELECTRONICAS_HABILITADAS` está cerrado por defecto. `GET /pendientes` y `POST /:id/reconsultar` (clave y motivo) operan sobre reservas de esta política, sin reenviar comprobantes. La aprobación técnica no habilita el flujo en producción.
