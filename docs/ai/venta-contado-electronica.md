# Venta electrónica local de contado

Reconocimiento opcional con `NOVAC_VENTA_CONTADO_ELECTRONICA_CONTABLE_HABILITADA=true` y política publicada de alcance contado. El crédito conserva su política independiente. El contador elige explícitamente el reconocimiento al aceptar DGII, fecha del documento, inventario y pago al aceptar. No se habilita por defecto.

Solo venta directa local en moneda funcional con efectivo que suma exactamente el total. Se excluyen pagos mixtos, cambio, conduces, viajes, anticipos y moneda extranjera. La reserva conserva pagos, documento, plantillas y cantidades; el worker aplica inventario y asiento una vez tras aceptación definitiva. Rechazo no aplica efectos; aceptación condicional o resultado incierto permanece pendiente. La reconsulta autorizada no retransmite. Los cierres bloquean pendientes y los pagos históricos no se editan.

API: `/configuraciones_reconocimiento_ventas_contado_electronicas` (index/create, pendientes y reconsultar). Permiso `configuracion_reconocimiento_ventas_contado_electronicas` con read_all/create. Crear requiere `configuracion_reconocimiento_venta_contado_electronica` con vigente_desde, reconocimiento, fecha_contable, inventario, pago y motivo. Reconsultar recibe clave y motivo.

## Contado mixto local

El alcance independiente `contado_mixto_local` admite exactamente efectivo y transferencia, ambos positivos y cuya suma coincide con el total en moneda funcional. Requiere `NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA=true` y política publicada para ese alcance; el gate permanece cerrado por defecto. La API anterior acepta `?alcance=contado_mixto_local` en las cuatro operaciones, con el mismo permiso y cuerpo. Sin parámetro conserva el alcance contado.

La plantilla `factura_venta_contado` debe mapear ambos medios a auxiliares distintas de activo, activas y con control vigente. La transferencia utiliza la cuenta explícitamente configurada en el mapeo; no se infiere un banco del documento. La reserva fija la resolución de cuentas y los pagos y se comprueba nuevamente al aplicar. No admite cambio, tarjeta, cheque ni divisas. La aceptación definitiva, rechazo y reconsulta siguen el circuito durable de contado.

## Tarjeta local

`?alcance=contado_tarjeta_local` selecciona una política independiente con el mismo contrato de API de contado. Requiere el gate `NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA=true`, cerrado por defecto. Solo admite un pago tarjeta por el total en moneda funcional. La plantilla debe mapear tarjeta a una auxiliar transitoria activa de activo sin vínculo bancario. La liquidación posterior utiliza el asiento histórico y el circuito existente de liquidaciones de tarjeta; no se reconoce el depósito bancario al aceptar la venta. Cheques, mezclas y divisas quedan fuera del alcance.

`?alcance=contado_efectivo_tarjeta_local` usa el mismo contrato con política y gate propios `NOVAC_VENTA_CONTADO_EFECTIVO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA` apagado por defecto. Admite un pago en efectivo y uno en tarjeta, positivos y por el total exacto en moneda funcional. La plantilla requiere auxiliares distintas; la tarjeta usa una transitoria sin vínculo bancario. La liquidación y reversa utilizan solo el importe histórico de la línea de tarjeta. No admite cambio, otros medios ni divisas.
