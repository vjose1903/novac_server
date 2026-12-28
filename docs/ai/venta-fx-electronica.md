# Venta electrónica local FX a crédito

La política de reconocimiento FX se publica por separado en `/configuraciones_reconocimiento_ventas_fx_electronicas`, con permiso `configuracion_reconocimiento_ventas_fx_electronicas` (read_all/create). POST recibe `configuracion_reconocimiento_venta_fx_electronica` con vigente_desde, reconocimiento, fecha_contable, inventario y motivo. No existe política predeterminada.

Requiere `NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA=true` y los gates existentes de ventas y partidas CxC FX. Solo venta local directa a crédito sin pagos ni conduces. Se conserva la tasa, moneda y versión histórica. Al aceptar definitivamente se aplica inventario WAC, asiento y partida CxC en una transacción. Rechazo sin efectos; aceptación condicional e incertidumbre quedan pendientes. Reconsulta autorizada sin retransmisión. Los cierres bloquean pendientes.
