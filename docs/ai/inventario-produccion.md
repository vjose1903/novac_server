# Existencias y snapshots de producción

## Producción normal

`POST /producciones` y las actualizaciones completas requieren `detalles_produccion`. Cada detalle guarda un snapshot de los artículos ingredientes y sus cantidades en la medida base (`cantidad_en_unidades`); esa cantidad se registra con medida canónica `Unidad`. El detalle de salida y sus snapshots se persisten dentro de la transacción antes de aplicar las entradas y salidas físicas.

La actualización de producciones valorizadas permanece bloqueada. La anulación se realiza con `POST /producciones/:id/revertir`, fecha efectiva, motivo y `request_key`; crea una reversa inmutable 1:1 y conserva producción, detalles, movimientos y asiento originales. La operación bloquea ledger, producción, detalles y artículos por ID ascendente; verifica las fuentes físicas/WAC y el asiento histórico cuando existe, período abierto, fecha no anterior, saldo y sufijos del ledger. Compensa movimientos físicos y WAC exactos. Si existe asiento original, genera uno inverso con sus mismas cuentas y líneas históricas, aunque contabilidad se haya apagado después. Si no existe asiento original, revierte solo físico y WAC; esto cubre producciones registradas con contabilidad apagada. Cualquier historial posterior no compensado o intercalado bloquea la operación antes de modificar inventario. Las producciones legacy sin fuentes verificables quedan bloqueadas.

Las producciones previas al snapshot de ingredientes no se pueden actualizar ni eliminar: no hay información confiable para reconstruir el consumo. Los movimientos físicos legacy no se migran ni se infiere su desglose.

Las rutas que aplican movimientos físicos obtienen primero el advisory lock común `Inventario::Ledger`, y luego bloquean los artículos en orden ascendente de ID. La apertura, el alta inicial de artículos y producción/histórico siguen este orden para que una aprobación no se cruce con una escritura concurrente.

## Producción histórica

`POST /historico_produccions` requiere `ingredientes` además de `historico_produccion`. Alta guarda el snapshot y aplica consumos/producción en la misma transacción. Edición y eliminación revierten las cantidades guardadas antes de modificar o borrar. Los registros históricos existentes sin snapshot quedan bloqueados para edición/eliminación.

## Claves idempotentes

Cada operación que pueda mover existencia (crear, actualizar o eliminar producción normal o histórica) debe enviar `idempotency_key`, una cadena de hasta 128 caracteres, en el cuerpo JSON. Se admite en el nivel raíz o dentro de `produccion` / `historico_produccion`. Cada operación lógica, incluso cada actualización y eliminación, usa una clave propia. Los clientes externos deben incluirla también en `PUT`/`PATCH` y `DELETE`; una solicitud sin clave se rechaza con un mensaje de negocio.

El servidor guarda un recibo durable por entidad, acción y clave, junto al fingerprint del payload, usuario y registro. Repetir la misma clave con el mismo fingerprint devuelve la respuesta original sin volver a mover existencias. Reutilizar una clave con otro payload, usuario o registro devuelve conflicto. El recibo persiste aunque el registro de producción se elimine, de modo que un retry de `DELETE` también es seguro. Las claves se conservan si se pierde una respuesta o falla la red; se genera una nueva al cambiar el payload o iniciar una operación distinta.

## Valoración y asiento de producción

Cada detalle de producción consume ingredientes y registra una entrada de producto terminado en unidades base. En la misma transacción y bajo el lock `Inventario::Ledger`, el sistema registra una salida WAC por cada `DetalleProduccionIngrediente` y una entrada WAC por `DetalleProduccion`. La entrada terminada capitaliza exclusivamente el valor WAC consumido por los ingredientes del detalle; conserva intactos los costos y fórmulas operativas del artículo. La cantidad física y el saldo WAC deben coincidir al iniciar cada transferencia, todos los artículos deben tener saldo inicial aprobado y la fecha efectiva debe pertenecer a un período abierto y respetar el orden del ledger.

Con contabilidad activa, la producción requiere la plantilla publicada `transferencia_inventario_produccion`. Esta admite exactamente un débito WAC de inventario de producto terminado y créditos WAC de inventario de ingredientes por sus detalles, todos resueltos dinámicamente desde `articulo/inventario`. El ledger conserva ocho decimales y el asiento seis: el total de cada producto terminado se redondea a seis decimales y cualquier residuo de redondeo dentro de la tolerancia acumulada de precisión se asigna a la última línea de ingrediente por ID que pueda absorberlo sin dejar un crédito negativo. Diferencias que superen esa tolerancia abortan la operación; no se usa una cuenta de redondeo. La falta de plantilla, cuenta, período o saldo también aborta la operación completa. El flujo no registra COGS de venta ni usa el grupo 7. Mano de obra, costos indirectos y mermas no se capturan ni se estiman.

El asiento de producción, los movimientos físicos, los saldos WAC y el recibo de idempotencia se confirman en la misma transacción. La reversa duradera compensa el asiento histórico sin recalcular la plantilla vigente. Los registros revertidos quedan visibles en el listado con estado derivado y no pueden editarse ni borrarse.

## Artículos y costeo

Actualizar un artículo no modifica `existencia`; el valor enviado por formularios existentes se ignora para evitar que un dato de pantalla desactualizado sobrescriba el stock. Los artículos nuevos pueden iniciar con la existencia enviada (el formulario actual usa cero). Los ajustes de saldo deben usar movimientos/apertura.

La producción usa el promedio ponderado móvil de inventario únicamente para transferir el valor de sus ingredientes al producto terminado; no actualiza `costo_principal`, fórmulas ni costos operativos capturados. Producción histórica no valorizada se bloquea cuando sus artículos ya tienen movimientos WAC, porque no existe fuente verificable para reconstruir su costo.
