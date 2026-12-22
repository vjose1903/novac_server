# Evidencia fiscal 606 y 607

La configuración fiscal se versiona por mes. Define RNC, régimen, modo de emisión, obligaciones 606/607, uso de ITBIS y cuentas auxiliares reales de ITBIS y retenciones. No se deducen obligaciones a partir del nombre del régimen.

## Operación

1. Registrar configuración con vigencia desde el primer día del mes. No se modifica una versión existente.
2. Clasificar cada factura o nota contabilizada mediante `POST /evidencias_fiscales`. Se exige documento y asiento automático único, activo y validado. Para 606/607 se suministran todos los campos fiscales indicados por la interfaz, incluidos importes cero y las líneas históricas de ITBIS. Una venta electrónica aceptada se clasifica como excluida de 607 con motivo. Los comprobantes de consumo B02 menores de RD$250,000 se resumen para la Oficina Virtual; los mayores se detallan.
3. Registrar las retenciones mediante `POST /retenciones_fiscales`, vinculando una línea de asiento manual validado de la fecha y tercero correspondientes. Una corrección requiere `POST /retenciones_fiscales/:id/revertir` con una línea inversa y motivo. No se generan asientos desde estos endpoints.
4. Consultar `GET /conciliacion_fiscal?periodo_fiscal_id=...&mes=...`. Identifica documentos sin evidencia, cambios, diferencias de ITBIS y líneas fiscales del mayor sin vincular.
5. Crear una declaración con `POST /declaraciones_fiscales` y descargar `GET /declaraciones_fiscales/:id/exportar?formato=606|607`. La versión conserva datos, líneas y transiciones. Una reapertura invalida la vigencia de la declaración del mes afectado; se registra una versión nueva después de conciliar. El resumen de consumo está en `snapshot.resumen_consumo` y se transcribe a la Oficina Virtual.
6. Después de presentar externamente, registrar el acuse en `POST /declaraciones_fiscales/:id/registrar_presentacion` con formato, fecha, referencia, huella del archivo y PDF en base64. La versión, archivo y acuse se conservan aunque se reabra el mes. `GET /declaraciones_fiscales/:id/acuse` y `archivo_presentado` requieren permisos explícitos. La verificación básica del PDF no acredita autenticidad; un responsable debe verificar el acuse contra la presentación externa. No se transmite a DGII desde este flujo.

## Límites

El flujo bloquea operaciones sin un asiento histórico verificable, tasas de cambio oficiales diferentes a las del asiento, percepciones no respaldadas, y retenciones parciales en varias fechas. Las retenciones de meses posteriores repiten el comprobante original para informar el pago. Los comprobantes anulados o notas sin posting requieren resolución explícita. La conciliación de ITBIS compara las cuentas configuradas con los importes históricos; las diferencias no se ajustan automáticamente. La remisión y prevalidación ante DGII son externas.

Referencias: [Instructivo 606](https://dgii.gov.do/publicacionesOficiales/bibliotecaVirtual/contribuyentes/formatoEnvioDatos/Documents/4-LlenadoyEnvioFormato606.pdf), [instructivo 607](https://dgii.gov.do/publicacionesOficiales/bibliotecaVirtual/contribuyentes/formatoEnvioDatos/Documents/5-InstructivoLlenadoyenvioFomato607.pdf), [retenciones posteriores](https://ayuda.dgii.gov.do/conversations/discusiones/retenciones-a-terceros-pagadas-posterior-a-factura-que-la-origina/65d7bcd85a724c45faddc9c6?commentId=65d890305a724c45fade0968).
