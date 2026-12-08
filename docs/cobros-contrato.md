# Contrato de cobro de recibos de ingreso

`POST /recibos_ingresos` (`RecibosIngreso.create_update_recibo`). El backend es la autoridad del cobro:
`CobroValidator` (app/services/cobro_validator.rb) valida **dentro de la transaccion y bajo los locks**
(clientes por id -> facturas por id -> secuencia del recibo) y antes de escribir nada. La mora automatica se
recalcula con `MoraCalculator` (BigDecimal) usando el balance bajo lock, el vencimiento y el historial de pagos
persistido (desempate por id del recibo, igual que el frontend). La anulacion usa el mismo orden de locks.

## Campos requeridos (sin compatibilidad hacia atras)

Recibo: `cliente_id`, `fecha_calculo` (`YYYY-MM-DD`, debe ser `Date.current` en la zona de la app), `bruto`, `mora`, `total`, `metodos_de_pago`, `devuelta`, `detalle_recibos[]`.

Por detalle: `cabecera_factura_id`, `deposito`, `mora` (mora recibida), `modo_mora` (`automatica` | `personalizada`), `mora_aplicable`, `balance_esperado`, y `porcentaje_mora` cuando es automatica (0, 1, 1.5 o 2).

## Reglas

- Factura existente, `tipo` venta/pre_venta, `estado` activo, no pagada, disponible para recibo y del `cliente_id` del recibo; sin facturas repetidas.
- Importes finitos, >= 0, maximo 2 decimales (se rechaza en lugar de redondear) y <= 999,999,999,999.99.
- `balance_esperado` == balance actual bajo lock; `deposito` <= balance.
- Distribucion: con `deposito > 0`, `mora` == `mora_aplicable`; con `deposito == 0`, `0 < mora <= mora_aplicable`.
- Automatica: `mora_aplicable` == mora recalculada por el servidor (igualdad a 2 decimales). Personalizada: cualquier valor >= 0 (condonacion intencional, sin tope ni relacion con la automatica).
- Cabecera: `bruto` == suma de depositos, `mora` == suma de moras, `total` == `bruto + mora`; `devuelta` >= 0. Los metodos de pago los valida `MetodoDePago.normalizar`.

## Errores (HTTP 409, `data.codigo` estable)

| codigo | cuando | `data` extra |
| --- | --- | --- |
| `contrato_desactualizado` | faltan campos nuevos o `modo_mora` invalido | - |
| `cobro_invalido` | cualquier otra validacion | - |
| `balance_cambiado` | `balance_esperado` != balance actual | `facturas[] { cabecera_factura_id, balance_servidor, balance_esperado, fecha_calculo }` |
| `mora_discrepancia` | mora automatica distinta de la del servidor | `facturas[] { cabecera_factura_id, mora_servidor, mora_enviada, balance_servidor, porcentaje, fecha_calculo }` |
| `fecha_calculo_discrepancia` | `fecha_calculo` != fecha actual (cruce de medianoche) | `fecha_servidor` |

Un deadlock o espera de lock agotada devuelve 409 con un mensaje de reintento (sin codigo).

## Limitaciones documentadas

- `usa_mora` esta en la configuracion de Firebase; leerla en el cobro agregaria una llamada de red con modo de fallo ambiguo, por lo que no se valida. Con mora deshabilitada el FE envia porcentaje 0; el servidor no puede imponer la mora.
- No hay un permiso identificable para la mora personalizada en el backend; no se valida.
- La edicion de un recibo existente (`id` en el cuerpo) no esta soportada por el flujo de validacion.

## Campos que el servidor define o no admite (`cobro_invalido`)

- `fecha_equivalente` en el cuerpo del recibo: la fecha la define el servidor (evita fijar una base de mora futura).
- `id` en el recibo o en cualquier detalle: la edicion de recibos no esta soportada; anule y cree uno nuevo.
- `detalle_recibos` que no sea un arreglo no vacio de objetos.
- `cliente_id` y `cabecera_factura_id` deben ser enteros positivos estrictos (entero o texto de solo digitos sin ceros a la izquierda ni espacios); `12.0`, `"12 "`, `"012"` y `"12abc"` se rechazan. Se normalizan una sola vez antes de bloquear y el mismo entero se usa en todo el flujo.

`mora_enviada` (en `mora_discrepancia`) es la mora aplicable que envio el cliente, para comparar con `mora_servidor`.

## Despliegue y rollback

El frontend es una app Electron con actualizacion gradual y el backend rechaza clientes viejos con `contrato_desactualizado`. Orden seguro:

1. Publicar primero (o de forma coordinada) el frontend nuevo: un backend viejo ignora los campos extra, asi que un frontend nuevo contra un backend viejo funciona.
2. Activar el backend nuevo cuando los equipos esten actualizados. Los equipos sin actualizar no podran cobrar tras activar el backend nuevo.

Rollback: revertir el backend restaura el comportamiento anterior y el frontend nuevo sigue funcionando (el backend viejo ignora los campos extra). Revertir solo el frontend con el backend nuevo activo bloquea los cobros. Ademas, `updateSecuencias` ahora incrementa la secuencia por `tipo_factura_id` (antes por `id` de la fila) y bajo lock; verificar en cada base que `secuencia_facturas.id` y `tipo_factura_id` coincidan para el recibo (17), conduce (15) y produccion (16) antes de desplegar.

## Reporte de cuentas por cobrar con mora

`GET custom/cuentas_cobrar` con `tipo` por_cliente e `include_mora` calcula la mora por factura con `MoraCalculator` (BigDecimal) usando el balance actual, `fecha_vencimiento`, los pagos (`detalle_recibos` con id de recibo) y la fecha de hoy del servidor. Respuesta: por factura `total_mora` y `total_calculado`; totales `mora` y `total_general` (suma de las filas). Facturas con balance 0, vencimiento nulo/invalido o sin pagos no generan mora ni error.

- `porcentaje_mora`: 0, 1, 1.5 o 2 (defecto 2); otro valor => 409 `porcentaje_mora_invalido`. Es un parametro del reporte, no una configuracion de empresa.
- Solo `por_cliente` calcula mora. `usa_mora` vive en Firebase y el backend no la lee: el FE no pide mora si esta desactivada.
- Limitacion conocida: el reporte filtra por fecha de emision y usa el balance actual (no reconstruye el balance a la fecha `hasta`); el subtitulo declara "Mora X% calculada al <hoy> con el balance actual".
