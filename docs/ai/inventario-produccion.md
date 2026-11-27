# Existencias y snapshots de producción

## Producción normal

`POST /producciones` y las actualizaciones completas requieren `detalles_produccion`. Cada detalle guarda un snapshot de los artículos ingredientes y sus cantidades en la medida base (`cantidad_en_unidades`); esa cantidad se registra con medida canónica `Unidad`. El detalle de salida y sus snapshots se persisten dentro de la transacción antes de aplicar las entradas y salidas físicas.

La actualización revierte las cantidades del snapshot anterior y luego aplica el conjunto nuevo dentro de la misma transacción. La eliminación revierte primero ingredientes y producto terminado. Si el producto terminado ya fue consumido y la reversión dejaría existencias negativas, la operación se rechaza y se conserva el registro.

Las producciones previas al snapshot de ingredientes no se pueden actualizar ni eliminar: no hay información confiable para reconstruir el consumo. Los movimientos físicos legacy no se migran ni se infiere su desglose.

Las rutas que aplican movimientos físicos obtienen primero el advisory lock común `Inventario::Ledger`, y luego bloquean los artículos en orden ascendente de ID. La apertura, el alta inicial de artículos y producción/histórico siguen este orden para que una aprobación no se cruce con una escritura concurrente.

## Producción histórica

`POST /historico_produccions` requiere `ingredientes` además de `historico_produccion`. Alta guarda el snapshot y aplica consumos/producción en la misma transacción. Edición y eliminación revierten las cantidades guardadas antes de modificar o borrar. Los registros históricos existentes sin snapshot quedan bloqueados para edición/eliminación.

## Claves idempotentes

Cada operación que pueda mover existencia (crear, actualizar o eliminar producción normal o histórica) debe enviar `idempotency_key`, una cadena de hasta 128 caracteres, en el cuerpo JSON. Se admite en el nivel raíz o dentro de `produccion` / `historico_produccion`. Cada operación lógica, incluso cada actualización y eliminación, usa una clave propia. Los clientes externos deben incluirla también en `PUT`/`PATCH` y `DELETE`; una solicitud sin clave se rechaza con un mensaje de negocio.

El servidor guarda un recibo durable por entidad, acción y clave, junto al fingerprint del payload, usuario y registro. Repetir la misma clave con el mismo fingerprint devuelve la respuesta original sin volver a mover existencias. Reutilizar una clave con otro payload, usuario o registro devuelve conflicto. El recibo persiste aunque el registro de producción se elimine, de modo que un retry de `DELETE` también es seguro. Las claves se conservan si se pierde una respuesta o falla la red; se genera una nueva al cambiar el payload o iniciar una operación distinta.

## Artículos y costeo

Actualizar un artículo no modifica `existencia`; el valor enviado por formularios existentes se ignora para evitar que un dato de pantalla desactualizado sobrescriba el stock. Los artículos nuevos pueden iniciar con la existencia enviada (el formulario actual usa cero). Los ajustes de saldo deben usar movimientos/apertura.

La producción registra cantidades físicas, no costo de ingredientes ni costo del producto terminado. El ledger valorizado y el promedio ponderado siguen sin aplicarse; `costeo_compras_habilitado` y `movimientos_fisicos_centralizados` permanecen `false`.
