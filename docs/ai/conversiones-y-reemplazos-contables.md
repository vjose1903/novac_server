# Conversiones y reemplazos de ventas

Con contabilidad activa, convertir una prefactura o cotización vinculada se bloquea antes de reservar o modificar documentos. El flujo legado llama `payFactura` sobre el origen, pero no conserva evidencia suficiente de un cobro ni de una entrega o contabilización previa. Debe definirse con el contador el tratamiento del origen, su saldo, el momento de salida y la relación entre documentos antes de habilitar la conversión.

El reemplazo de un comprobante por otro también permanece bloqueado: el flujo legado desactiva el original antes de la respuesta fiscal y copia el documento. Se requiere una política aprobada para conservar o compensar el asiento original, CxC y WAC, con referencia fiscal durable y manejo de rechazo y reconsulta. No debe duplicarse el hecho económico. La operación electrónica no se habilita por este documento.
