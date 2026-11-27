# Apertura inicial de inventario

## Alcance

Este flujo captura el saldo físico inicial por artículo y el costo unitario funcional indicado por el contador. No infiere el costo desde `articulos.costo_principal`. La aprobación crea una foto inicial en `saldos_inventario_valorizados`, un movimiento inicial inmutable en `movimientos_inventario_valorizados` y sincroniza `articulos.existencia` para compatibilidad con pantallas existentes.

La existencia del artículo se sincroniza desde cero o desde el saldo previo mediante un movimiento físico que registra únicamente la diferencia entre el valor actual y el objetivo aprobado. Si la diferencia es cero, no se crea un movimiento físico vacío. El saldo valorizado y el movimiento de apertura se guardan en la misma transacción; si falla la sincronización física, también se revierte la aprobación.

La cantidad física y la existencia del artículo usan `NUMERIC(30,12)` para conservar hasta 18 dígitos enteros y 12 decimales. La salida del serializer de artículos y cantidades calculadas conserva el contrato JSON numérico anterior; cálculos y persistencia del backend usan `BigDecimal`.

La migración de precisión no permite rollback automático porque volver a `float`/`integer` podría destruir fracciones ya registradas.

El saldo valorizado refleja únicamente la apertura inicial mientras las compras, ventas y producción sigan usando los movimientos físicos anteriores sin valoración. No debe presentarse como el saldo valorizado actual ni como soporte de costo promedio/COGS completo hasta integrar esos flujos.

## Permiso

El seed registra el permiso `apertura_inventario` con acciones `create`, `read_one`, `update` y `approve`. La acción de aprobar se autoriza aparte de editar.

## API

- `GET /apertura_inventario`: devuelve el borrador o la apertura más reciente y el conjunto actual de artículos inventariables activos.
- `POST /apertura_inventario`: crea un único borrador.
- `PUT /apertura_inventario/:id`: reemplaza fecha y líneas mientras siga en borrador.
- `POST /apertura_inventario/:id/approve`: aprueba de forma transaccional e idempotente.

Crear y actualizar aceptan:

```json
{
  "apertura_inventario": {
    "fecha_corte": "2026-11-26",
    "request_key": "cliente-generado-uuid",
    "recapturar_snapshot": false,
    "detalles": [
      {
        "articulo_id": 1,
        "cantidad_base": 12.5,
        "costo_unitario_funcional": 100.25,
        "existencia_snapshot": 10,
        "articulo_updated_at_snapshot": "2026-11-26T12:00:00.000000Z"
      }
    ]
  }
}
```

La cantidad se expresa en la medida base del artículo. El costo funcional debe suministrarlo una persona contable; el backend no lo toma de `costo_principal`. Deben enviarse todos los artículos inventariables activos, sin duplicados, con valores no negativos. Una cantidad cero exige costo cero. Los dos campos snapshot deben copiarse del GET y sirven como precondición para impedir que una captura obsoleta cambie el inventario.

Si cambia la existencia o `updated_at` de algún artículo entre la captura y guardar/aprobar, el endpoint rechaza la operación y solicita recapturar. En `PUT`, la recaptura solo ocurre si se envía `recapturar_snapshot: true`; debe mostrarse explícitamente al usuario antes de confirmar. `POST` no permite recapturar: debe obtener una nueva lista antes de crear el borrador.

Aprobar acepta:

```json
{
  "apertura_inventario": {
    "request_key": "cliente-generado-uuid-de-aprobacion"
  }
}
```

Todas las respuestas exitosas conservan la envoltura `{ "data": ..., "msg": [...] }`. El objeto `data` contiene `apertura`, `apertura_aprobada` y `articulos`. La aprobación exige que la fecha sea la fecha actual del servidor, pertenezca a un mes fiscal abierto y que el conjunto de artículos y sus snapshots sigan vigentes. Así no se aplica una apertura sobre movimientos que pudieron ocurrir después de una fecha pasada.

## Inmutabilidad y reintentos

Una apertura aprobada no se puede editar ni borrar. Los movimientos valorizados tampoco admiten actualización o eliminación; las correcciones futuras requieren movimientos compensatorios. Las claves de creación y aprobación son idempotentes: reutilizar una clave con una solicitud de creación distinta se rechaza.

## Fundación del ledger valorizado

Los movimientos conservan la referencia fuerte `apertura_inventario_detalle_id` para aperturas; para futuros orígenes se agrega identidad polimórfica canónica de origen y línea, dirección explícita y referencia única a movimiento de reverso. La identidad polimórfica no crea claves foráneas reales hacia cada tipo de documento. `request_key` sigue siendo única y `request_fingerprint` permite aceptar un reintento idéntico y rechazar una clave reutilizada con datos distintos. Los eventos permanecen inmutables; las correcciones requieren reversos.

La apertura y los registradores futuros comparten el advisory lock de `Inventario::Ledger` dentro de la transacción. Esta fundación no integra todavía compras, ventas, conduces, devoluciones, producción ni ajustes, y no activa costo promedio o COGS. El saldo valorizado sigue describiendo la apertura hasta que esos flujos escriban y reviertan mediante el ledger.
