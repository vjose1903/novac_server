# Nota de crédito electrónica local

El gate `NOVAC_NOTAS_ELECTRONICAS_LOCALES_HABILITADAS` está cerrado por defecto. El contador debe registrar una política versionada y motivada en `/configuraciones_reconocimiento_notas_credito`, con permiso `configuracion_reconocimiento_notas_credito` (`read_all` para consultar, `create` para publicar y reconsultar). La vigencia empieza el primer día del mes actual o futuro. No hay política predeterminada.

El alcance admite una venta local a crédito en moneda funcional, con asiento histórico validado, sin cobros, conduces ni movimientos financieros aplicados. Se reserva el documento y se conserva la huella de sus datos y de la solicitud fiscal. Solo la aceptación definitiva habilita la aplicación transaccional de saldo, inventario, WAC y asiento sobre las cuentas históricas. Un rechazo libera la reserva sin efectos locales. Una respuesta incierta o condicional mantiene la reserva; la reconsulta autorizada consulta el comprobante existente sin retransmitirlo. Los cierres y las operaciones sobre el saldo quedan bloqueados mientras exista la reserva.

`GET /configuraciones_reconocimiento_notas_credito/pendientes` lista hasta 100 reservas; `POST /configuraciones_reconocimiento_notas_credito/:id/reconsultar` recibe `clave` y `motivo`. Las claves no pueden reutilizarse para otra solicitud.

Las notas de contado, débito, compras y variantes fuera del alcance permanecen bloqueadas con contabilidad activa. La anulación local de notas electrónicas sigue prohibida; cualquier corrección fiscal requiere el flujo autorizado correspondiente. La aceptación técnica no activa el gate ni sustituye la aprobación contable.
