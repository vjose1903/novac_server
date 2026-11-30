# Clasificación financiera de cuentas

## Alcance

Este módulo prepara la clasificación de cuentas que necesitarán los reportes financieros. Aún no genera Estado de Resultados ni Balance General, no modifica asientos y no completa automáticamente un catálogo manual. Las cuentas manuales permanecen sin clasificar hasta que alguien con permiso las mapee.

Las categorías disponibles son independientes por estado, y cada cuenta se limita al estado que corresponde a su tipo (`N` nominal: Estado de Resultados; `R` real: Balance):

- Estado de Resultados: `ingreso`, `contraingreso`, `costo`, `contracosto`, `gasto`, `gasto_financiero`, `otros_ingresos`, `otros_gastos`.
- Balance: `activo`, `contraactivo`, `pasivo`, `patrimonio`.

No hay inferencia por descripción, código, grupo secuencial, tipo ni naturaleza débito/crédito. No se crea el grupo 7.

## Vigencias e herencia

`ClasificacionFinancieraCuenta` es append-only y conserva cuenta, fecha de vigencia, actor y motivo. Para cada dimensión se busca primero la cuenta y luego sus ancestros: la clasificación vigente del ancestro más cercano gana, aunque un ancestro más lejano tenga una fecha más reciente.

Cada campo de categoría se resuelve independientemente. Un `null` en la fila no cambia esa dimensión y deja que continúe la herencia; el valor `heredar` invalida el override vigente en esa cuenta para esa dimensión y continúa buscando en el ancestro más cercano. La otra dimensión puede continuar heredándose. Una cuenta puede tener ambas dimensiones clasificadas si la configuración lo indica.

Los registros de usuario requieren actor autenticado y motivo. El catálogo estándar utiliza una vigencia sentinel `0001-01-01`, sin actor humano y con motivo fijo del seed; sólo se aplica al crear el catálogo por defecto. Las declaraciones están en `G_CATALOGO_DEFAULT`, no se deducen de nombres y no se usan para hacer backfill en catálogos ya existentes.

## API

- `GET /clasificaciones_financieras_cuentas?fecha=YYYY-MM-DD` devuelve cuentas, clasificación resuelta por dimensión y diagnóstico de auxiliares activos sin categoría efectiva. `fecha` es opcional y por defecto usa la fecha actual.
- `PUT /clasificaciones_financieras_cuentas` registra una nueva fila histórica. Ejemplo:

```json
{
  "clasificacion_financiera_cuenta": {
    "cuenta_contable_id": 123,
    "vigente_desde": "2026-12-01",
    "estado_resultados_categoria": "gasto",
    "balance_categoria": null,
    "confirmar_reinterpretacion_historica": false,
    "motivo": "Clasificación aprobada por contabilidad"
  }
}
```

Para dejar de sobrescribir una dimensión y volver al ancestro más cercano se envía `heredar`; `null` significa que esa fila no cambia la dimensión. No se acepta una solicitud con ambas dimensiones `null`.

El PUT admite `confirmar_reinterpretacion_historica` como booleano explícito. Por defecto debe ser `false`: si la vigencia alcanza asientos validados, la operación se rechaza. Si el contador marca `true`, se permite el backdating y la fila guarda `reinterpretacion_historica=true` únicamente cuando la vigencia realmente alcanza asientos. El actor autenticado y el motivo obligatorio quedan en la misma fila como evidencia. Asientos validados sin fecha siempre bloquean el registro, incluso con confirmación.

La categoría debe concordar con el origen natural de la cuenta (`D` débito, `C` crédito). Para cuentas nominales, `ingreso`, `otros_ingresos` y `contracosto` requieren `C`; `contraingreso`, `costo`, `gasto`, `gasto_financiero` y `otros_gastos` requieren `D`. Para cuentas reales, `activo` requiere `D`; `contraactivo`, `pasivo` y `patrimonio` requieren `C`. `heredar` no valida el origen de la cuenta local porque la categoría efectiva procede del ancestro. Toda incompatibilidad se rechaza en backend.

El permiso dedicado `clasificacion_financiera_cuenta` expone `read_all` y `update`. El actor se toma de la sesión y no del payload. Una cuenta y fecha sólo admiten una fila; corregir una clasificación requiere una nueva fecha de vigencia. Sin confirmación se rechaza cualquier nueva vigencia que afectaría asientos activos validados de la cuenta o sus descendientes fechados desde esa vigencia en adelante; una confirmación explícita permite ese backdating y queda auditada en la fila. Siempre se rechaza si existe algún asiento validado sin fecha, porque no es posible establecer su posición temporal. El diagnóstico exige Estado de Resultados para auxiliares nominales (`tipo=N`) y Balance para auxiliares reales (`tipo=R`); devuelve el tipo y las dimensiones faltantes. Otros tipos quedan marcados como no soportados y no se clasifican automáticamente. Cambiar el tipo N/R de una cuenta o reparentar un subárbol con asientos validados también queda bloqueado.

## Catálogo default

El seed declara estas clasificaciones explícitamente: `ACTIVOS` como activo, `PASIVOS` como pasivo, `CAPITAL SOCIAL` como patrimonio, `DEPRECIACION ACUMULADA` como contraactivo, `VENTAS` como ingreso, sus descuentos sobre ventas como contraingreso, `COSTO DE VENTAS` como costo, sus descuentos sobre compras como contracosto, `GASTOS` como gasto y `GASTOS FINANCIEROS` como gasto financiero. Las cuentas descendientes heredan salvo override explícito. La clasificación se asocia por ID al crear cada cuenta dentro de la transacción del catálogo; las claves de clasificación se extraen antes de enviar parámetros al modelo de cuenta.

El endpoint de catálogo default serializa la comprobación de catálogo vacío con un advisory lock singleton; un segundo request no puede crear un catálogo concurrente. Un fallo revierte grupos, cuentas, clasificaciones y plantillas de esa creación. No se aplica ningún backfill ni se sobrescriben filas de clasificación existentes.

## Reportes que consumen la clasificación

El Estado de Resultados resuelve dimensión nominal por fecha del asiento. El Balance General resuelve dimensión Balance para cada auxiliar real a la fecha de corte y bloquea si falta la categoría efectiva de una cuenta con saldo distinto de cero. Ningún informe infiere categorías.

## Limitaciones de clasificación

- La herencia consulta la jerarquía de cuentas actual. Reparentar una cuenta después de contabilizar puede cambiar qué clasificación heredada ve una fecha histórica. La edición de jerarquía debe bloquearse para cuentas con asientos o deberá incorporarse un snapshot histórico de ancestros antes de activar reportes oficiales.
- El modelo ahora rechaza reparentar una cuenta si ella o algún descendiente tiene líneas en asientos validados. Se bloquea conservadoramente aunque los asientos correspondan a una fecha posterior al cambio propuesto; las cuentas sin historia validada pueden reparentarse.
- El bloqueo de fechas se basa en asientos con `estado = true` e `is_validated = true`; contabilizaciones pendientes/fallidas no determinan clasificación contable.
- Los informes bloquean los casos con saldo o movimientos que no pueden clasificarse de forma verificable; el diagnóstico de configuración sigue siendo la forma de encontrar auxiliares pendientes antes de consultar un informe.
- Esta fase no clasifica cuentas de catálogos manuales ni otras empresas que ya tengan cuentas creadas.
