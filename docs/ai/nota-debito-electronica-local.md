# Nota de débito electrónica local

Admite ajustes monetarios sin movimiento físico sobre una venta local a crédito con asiento histórico válido, sin cobros ni conduces. La nota reserva la factura mientras se resuelve DGII. Solo la aceptación definitiva aplica CxC y asiento histórico; rechazo no aplica efectos y aceptación condicional permite reconsulta sin retransmisión. Las notas electrónicas no se anulan desde el flujo local.

La política requiere `reconocimiento: al_aceptar_dgii`, `fecha_contable: fecha_documento`, `inventario: sin_movimiento` y motivo. Se publica en `/configuraciones_reconocimiento_notas_debito` con raíz `configuracion_reconocimiento_nota_debito`; permiso `configuracion_reconocimiento_notas_debito` (`read_all`, `create`). Gate cerrado por defecto: `NOVAC_NOTAS_DEBITO_ELECTRONICAS_LOCALES_HABILITADAS`. No cubre FX, contado, devoluciones ni notas con conduces.
