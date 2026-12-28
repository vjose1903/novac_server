# Venta electrónica con conduces de costo diferido

Solo ventas locales a crédito cuyas líneas están cubiertas íntegramente por conduces independientes con snapshot contable `al_facturar`. El despacho conserva su salida física y WAC; la aceptación definitiva reclasifica la cuenta transitoria a costo de ventas una sola vez, usando las cuentas históricas del despacho. El rechazo libera la asignación; una aceptación condicional conserva la reserva hasta una reconsulta autorizada sin retransmisión.

La política se publica sin valores predeterminados en `/configuraciones_reconocimiento_ventas_conduces_diferidos_electronicas`, con permiso `configuracion_reconocimiento_ventas_conduces_diferidos_electronicas` (`read_all` y `create`). POST recibe `configuracion_reconocimiento_venta_conduces_diferidos_electronica` con `vigente_desde`, `reconocimiento`, `fecha_contable`, `inventario` y `motivo`. `GET /pendientes` y `POST /:id/reconsultar` usan el mismo contrato de reconocimiento de ventas.

El gate `NOVAC_VENTA_CONDUCES_DIFERIDOS_ELECTRONICA_CONTABLE_HABILITADA` está cerrado por defecto y requiere también el gate de conduces `al_facturar`. No admite FX, contado, mezclas ni despachos sin contabilidad histórica. Requiere aprobación y activación independiente en producción.
