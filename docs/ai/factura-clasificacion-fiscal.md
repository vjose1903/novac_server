# Clasificación fiscal por línea de factura

`detalle_facturas.calcular_itbis_snapshot` conserva si la línea quedó gravada cuando se registró la factura. Es nullable para no inventar el estado histórico de facturas existentes.

- El formulario calcula el valor efectivo con la configuración Firebase `calcular_itbis` y la bandera del artículo, y lo envía como `calcular_itbis_snapshot`.
- El backend persiste el valor recibido; acepta también `calcular_itbis` para clientes compatibles con el contrato previo. Rails no valida la bandera global, porque no es una fuente disponible/confiable del lado del servidor.
- Al serializar, `calcular_itbis` usa el snapshot cuando existe y, en registros legacy con snapshot `NULL`, conserva el fallback de la bandera actual del artículo. Cuando se solicita `calcular_itbis`, también se serializa `calcular_itbis_snapshot` en bruto para que el formulario pueda reconocer los registros legacy.
- Los reportes/documentos eCF que leen `detalle_facturas[].calcular_itbis` reciben la clasificación snapshot para registros nuevos y el fallback legacy para los antiguos. En el payload DGII, `articulo.calcular_itbis` también se sobrescribe con la clasificación de la línea: en notas de crédito se toma del `DetalleFactura` de origen asociado a `DetalleFacturaNota`; si el origen no tiene snapshot, se usa la bandera actual del artículo.

Al abrir facturas existentes, el formulario deja en `NULL` el snapshot legacy y conserva sus importes `total` e `itbis`; no copia el valor actual del artículo al registro histórico. Si el usuario modifica explícitamente la línea, el recálculo de formulario puede usar la clasificación efectiva actual y capturarla como snapshot.

Este campo solo registra la clasificación; no recalcula importes, ITBIS, costo de inventario ni asientos en Rails. La bandera global sigue siendo frontend-only y su enforcement server-side no forma parte de este contrato.
