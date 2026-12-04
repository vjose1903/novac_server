# Evidencia monetaria en asientos manuales

## Alcance disponible

El endpoint de asientos manuales acepta evidencia monetaria opcional por cada elemento de `detalles_asientos_contables`:

```json
{
  "evidencia_moneda": {
    "divisa_id": 2,
    "importe_divisa": "100.000000",
    "tasa_aplicada": "59.2500000000",
    "fecha_tasa": "2026-12-04",
    "fuente_tasa": "manual"
  }
}
```

El servidor busca una divisa activa, toma su código y determina `es_moneda_funcional_snapshot` desde el indicador de divisa funcional disponible al guardar. El cliente no puede enviar ni sustituir esos snapshots ni asociar una fila de plantilla/tasa de cambio. Si la divisa es funcional, la tasa debe ser exactamente `1`. La tasa y el importe se validan como `BigDecimal`, con escalas máximas 10 y 6 respectivamente; el producto, redondeado a seis lugares con `ROUND_HALF_UP`, debe coincidir con el débito o crédito GL.

No se consulta ni se infiere una tasa desde `Divisa.current_tasa` o `TasaCambio`. La tasa y fecha recibidas son la evidencia explícita del usuario.

La moneda funcional actual se reconoce por la única fila `Divisa` activa con `is_principal = true`. Si no hay exactamente una, la captura monetaria se rechaza. Antes del primer detalle GL, la selección se serializa y el servidor mantiene una sola divisa principal activa; seleccionar otra limpia la bandera de las demás incluso si están inactivas. Desactivar la principal la desmarca, y reactivarla no la restaura si ya hay otra principal activa. Si hay varias divisas legacy inactivas marcadas y ninguna activa, la reactivación falla cerrada y limpia esas banderas; un usuario debe escoger la principal explícitamente. Una vez que existe cualquier detalle GL, cambiar `is_principal` o desactivar la moneda principal queda bloqueado. La transacción del asiento toma el mismo advisory lock que la configuración de divisas; las escrituras y capturas de cuentas bancarias comparten un lock y bloquean sus filas en orden de id. Cada evidencia guarda `es_moneda_funcional_snapshot` y `divisa_codigo_snapshot`; esos valores no se reconstruyen desde la configuración actual. El sistema todavía no implementa una transición formal de moneda funcional, conversión de saldos ni reexpresión histórica.

Las divisas no funcionales solo se aceptan cuando la cuenta GL seleccionada tiene un vínculo bancario activo inequívoco con esa divisa y coincide con `divisa_id`. Sin vínculo, o con vínculos a varias divisas, el servidor rechaza la captura extranjera. Repetir bancos de la misma divisa sigue siendo inequívoco. Una cuenta de caja sin vínculo bancario no habilita evidencia de moneda extranjera.

## Metadata del selector del diario

La consulta `GET /cuentas_contables?only_aux=true&label=true` incorpora a cada auxiliar:

```json
"contexto_divisa_banco": {
  "estado": "sin_vinculo | unica_divisa | ambiguo",
  "divisa_id": null,
  "divisa_codigo": null,
  "es_moneda_funcional": null
}
```

En `unica_divisa`, `divisa_id` y `divisa_codigo` identifican la única divisa distinta encontrada entre cuentas bancarias y divisas activas que referencian el auxiliar. Una referencia por cuenta prima corresponde a la moneda funcional actual. `es_moneda_funcional` compara esa divisa con la única divisa activa marcada principal; si hay cero o varias, su valor es `null`. En `sin_vinculo` y `ambiguo`, los tres metadatos son `null`. El contexto de captura solo describe relaciones activas y no deriva tasas. Las salvaguardas de historia usan también vínculos bancarios inactivos: los detalles GL legacy sin evidencia de cualquier cuenta bancaria, incluso doméstica, no se pueden editar, quitar, borrar ni re-fechar. Tampoco se permite reconfigurar un vínculo que preserve esos detalles, ni desactivar o eliminar una cuenta bancaria con cualquier detalle GL. Se conserva el GL y se exige una reversa compensatoria.

## Persistencia, lectura y correcciones

La evidencia se guarda junto al detalle dentro de la transacción de alta/actualización del asiento. La respuesta de detalle incluye `evidencia_moneda` con `divisa_id`, `divisa_codigo_snapshot`, `importe_divisa`, `tasa_aplicada`, `fecha_tasa`, `fuente_tasa` y `es_moneda_funcional_snapshot`.

Los detalles con evidencia son inmutables: no se editan ni eliminan ni se refecha su encabezado. El API sí permite reenviar el detalle intacto como parte de una actualización de comentario; la cuenta y los importes deben permanecer iguales, y el payload no debe reenviar ni reemplazar la evidencia. Ese no-op no ejecuta guardados del detalle ni altera el snapshot. Las correcciones requieren un asiento compensatorio o reversa. La evidencia también es append-only. Una línea nueva vinculada a una divisa bancaria extranjera requiere evidencia. Una línea legacy de moneda funcional que se mueve a una cuenta extranjera también requiere evidencia. Las líneas legacy sin evidencia se conservan como están si están ligadas a una cuenta bancaria: no se pueden cambiar, eliminar, retirar del arreglo de líneas ni usar para re-fechar el asiento, aunque hoy el banco o la divisa esté inactivo. Sin un snapshot histórico no es posible probar con seguridad la relación monetaria original, por lo que la protección incluye cuentas domésticas. La FK de línea de plantilla puede ser nula solo para fuente `manual`; las demás fuentes requieren línea de plantilla. La fuente `apertura` sigue bloqueada hasta que exista su flujo explícito.

Este slice conserva evidencia, pero no convierte líneas GL, no calcula FX, no crea ganancias/pérdidas de cambio y no habilita el estado de flujo de efectivo.
