# Conversión informativa

Una cotización o preventa local en moneda funcional puede convertirse íntegramente en una venta normal, con el mismo cliente, líneas e importes. El origen no se paga ni se modifica. El vínculo y su snapshot se guardan en la transacción de la venta; se bloquea otra conversión o edición del origen. La conversión electrónica y parcial permanece bloqueada.

La política se publica sin valor por defecto en `/configuraciones_conversiones_informativas` con permiso `configuracion_conversion_informativa`. El POST requiere `configuracion_conversion_informativa` con `vigente_desde`, `tratamiento=conservar_origen_sin_efectos` y `motivo`. La configuración es versionada y su aprobación es responsabilidad del contador.
