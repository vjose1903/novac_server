# Venta electrónica con conduces independientes

Alcance: venta local a crédito con líneas asignadas íntegramente a conduces independientes con política histórica `al_conducir` y COGS validado. Se reserva la asignación mientras DGII resuelve; se conserva la salida y no se repite el costo. Al aceptar se contabiliza la venta y CxC; rechazo libera la reserva sin efectos. Las variantes `al_facturar`, FX, contado, reemplazos y mezclas no están habilitadas.

La política se publica sin valores predeterminados en `/configuraciones_reconocimiento_ventas_conduces_electronicas`, con permiso `configuracion_reconocimiento_ventas_conduces_electronicas` (read_all/create). POST usa `configuracion_reconocimiento_venta_conduces_electronica` con vigente_desde, reconocimiento, fecha_contable, inventario y motivo. Gate cerrado: `NOVAC_VENTA_CONDUCES_ELECTRONICA_CONTABLE_HABILITADA`. Reconsulta autorizada sin retransmisión.
