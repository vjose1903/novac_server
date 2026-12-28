# Venta electrónica local de contado

Reconocimiento opcional con `NOVAC_VENTA_CONTADO_ELECTRONICA_CONTABLE_HABILITADA=true` y política publicada de alcance contado. El crédito conserva su política independiente. El contador elige explícitamente el reconocimiento al aceptar DGII, fecha del documento, inventario y pago al aceptar. No se habilita por defecto.

Solo venta directa local en moneda funcional con efectivo que suma exactamente el total. Se excluyen pagos mixtos, cambio, conduces, viajes, anticipos y moneda extranjera. La reserva conserva pagos, documento, plantillas y cantidades; el worker aplica inventario y asiento una vez tras aceptación definitiva. Rechazo no aplica efectos; aceptación condicional o resultado incierto permanece pendiente. La reconsulta autorizada no retransmite. Los cierres bloquean pendientes y los pagos históricos no se editan.

API: `/configuraciones_reconocimiento_ventas_contado_electronicas` (index/create, pendientes y reconsultar). Permiso `configuracion_reconocimiento_ventas_contado_electronicas` con read_all/create. Crear requiere `configuracion_reconocimiento_venta_contado_electronica` con vigente_desde, reconocimiento, fecha_contable, inventario, pago y motivo. Reconsultar recibe clave y motivo.
