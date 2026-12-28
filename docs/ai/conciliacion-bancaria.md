# Conciliación bancaria (primer slice backend)

## Alcance implementado

Este slice cubre conciliaciones manuales para una cuenta bancaria cuya divisa es la principal de la instalación. Cada conciliación usa un intervalo dentro de un único período fiscal y meses que siguen abiertos. El usuario captura líneas del extracto y empareja cada una manualmente, una a una, con líneas exactas de asientos GL activos y validados para la cuenta contable auxiliar asociada al banco.

Los saldos se calculan desde `DetalleAsientoContable` y `CabezaAsientoContable`: débito menos crédito. No se usan `CuentaBancaria.balance_inicial_banco`, `balance_inicial_libro` ni `fecha_primera_conciliacion` para inferir aperturas. La primera apertura se ingresa explícitamente y debe ser igual al saldo GL validado hasta el día anterior. Tras cerrar un intervalo, el siguiente empieza el día siguiente y su saldo inicial debe ser el saldo final de extracto anterior y coincidir con GL.

No se crean asientos ni ajustes. El saldo en tránsito es actividad GL validada del intervalo que no se emparejó con el extracto. La fórmula de cierre es:

```text
saldo ajustado banco = saldo final del extracto + movimientos GL no emparejados (débito - crédito)
saldo libro = saldo GL acumulado validado hasta el cierre del intervalo
diferencia = saldo ajustado banco - saldo libro
```

El cierre exige todas las partidas del extracto emparejadas, la igualdad entre saldo inicial más movimientos del extracto y saldo final, y diferencia cero entre banco ajustado y libro. No crea asientos, infiere causas ni corrige diferencias.

El cierre mensual se bloquea si existe una conciliación bancaria abierta cuyo rango se cruce con el mes. Así se evita cerrar el período fiscal y dejar una conciliación abierta imposible de finalizar.

## API

Todas las rutas requieren sesión y permisos independientes `conciliacion_bancaria`.

### Listar conciliaciones

`GET /conciliaciones_bancarias?cuenta_bancaria_id=:id&estado=abierta|cerrada|cancelada`

Respuesta `data` es una lista de conciliaciones con snapshot de cuenta, divisa, GL y período, rango, saldos, partidas y `resultado_cierre`. Para conciliaciones abiertas este objeto es una vista previa calculada con el GL validado actual; al cerrar, los mismos importes quedan persistidos como snapshot auditable.

Las partidas exponen `match` como match activo (o `null`) y `historial_matches` como la lista completa de vínculos, incluidos los desvinculados. Cada elemento del historial incluye los IDs de línea/asiento, snapshots de referencia y fechas del extracto/libro, importe, usuario y fecha de creación, `activo`, usuario que desvinculó y `desvinculado_at`.

### Consultar conciliación

`GET /conciliaciones_bancarias/:id`

### Abrir intervalo

`POST /conciliaciones_bancarias`

```json
{
  "conciliacion_bancaria": {
    "cuenta_bancaria_id": 4,
    "fecha_desde": "2026-01-01",
    "fecha_hasta": "2026-01-31",
    "saldo_inicial_extracto": "1000.00",
    "saldo_final_extracto": "1350.00"
  }
}
```

La cuenta debe estar activa, vinculada a una cuenta GL auxiliar activa y usar la divisa principal. Se valida que el rango pertenezca a un período fiscal abierto y no atraviese meses cerrados. Solo se permite una conciliación abierta por cuenta y no puede haber solapamiento. Una vez que existe un cierre previo, el rango debe comenzar el día siguiente al cierre anterior y conservar su saldo final como saldo inicial.

El endpoint existente `GET /cuentas_bancarias` expone dentro de `divisa` los campos `is_principal` y `estado`, y dentro de `cuenta_contable` los campos `estado` e `is_control`, además de sus campos previos. Esto permite filtrar cuentas bancarias elegibles sin cambiar el contrato anterior.

### Capturar partida manual del extracto

`POST /conciliaciones_bancarias/:id/partidas`

```json
{
  "partida_extracto_bancario": {
    "fecha": "2026-01-05",
    "referencia": "TRX-100",
    "descripcion": "Depósito",
    "monto": "350.00"
  }
}
```

El monto es firmado: positivo para entradas al banco y negativo para salidas. La referencia debe ser única dentro del extracto. La partida debe tener fecha dentro del rango.

### Consultar líneas GL conciliables

`GET /conciliaciones_bancarias/:id/candidatos`

Devuelve todas las líneas de la cuenta bancaria del rango que estén activas, validadas y sin match activo. No busca sugerencias ni selecciona una línea en nombre del usuario.

### Emparejar / desvincular

`POST /conciliaciones_bancarias/:id/partidas/:partida_id/match`

```json
{ "detalle_ids": [821, 822] }
```

También acepta `{ "detalle_asiento_contable_id": 821 }` para el contrato anterior. Seleccione de 1 a 100 líneas GL para una partida del extracto. Valida cuenta, rango, asiento activo/validado, disponibilidad exclusiva de cada línea y suma firmada exacta en moneda del extracto. `POST /conciliaciones_bancarias/:id/partidas/:partida_id/unmatch` desvincula todo el grupo y conserva el historial con usuario y fecha; solo se permite antes del cierre.

### Cerrar

`POST /conciliaciones_bancarias/:id/close`

No requiere payload. Revalida período y snapshot, saldo de apertura GL, todas las partidas, todos los matches, saldo final del extracto y saldo en tránsito. El `resultado_cierre` de show/list incluye `saldo_libro_apertura_snapshot`, `saldo_libro_inicial`, `saldo_libro_final`, `movimientos_gl_transito`, `saldo_banco_ajustado`, `diferencia`, `diferencia_saldo_apertura`, `saldo_extracto_calculado`, `diferencia_movimientos_extracto`, `partidas_extracto_pendientes`, `cuadra` y `cerrado`. En estado abierto son importes calculados para revisar y compara GL inicial actual con el snapshot tomado al abrir; cerrado conserva el cálculo de cierre y marca `cerrado: true`. Un cierre exitoso es inmutable. Las líneas GL vinculadas a conciliaciones cerradas no pueden editarse ni borrarse por los modelos Rails.

### Cancelar un borrador abierto

`POST /conciliaciones_bancarias/:id/cancel`

```json
{ "motivo": "Se capturó el rango equivocado" }
```

Solo se cancela una conciliación `abierta`; el motivo es obligatorio y admite hasta 500 caracteres. La operación registra `estado: cancelada`, `cancelada_at`, `usuario_cancelador_id` y `motivo_cancelacion`, y en la misma transacción desvincula cada match activo con fecha y usuario. Conserva la cabecera, partidas y todos los matches históricos. La respuesta de consulta incluye esos datos en `cancelacion` y devuelve `resultado_cierre: null`. Una conciliación cancelada solo se puede consultar; no se puede agregar partidas, emparejar/desvincular, cerrar ni cancelar otra vez. Una cerrada nunca se puede cancelar. Los rangos cancelados no afectan la continuidad/solapamiento y no bloquean el cierre mensual.

Para corregir una conciliación abierta mal capturada, cancélala indicando el motivo y crea otra desde el flujo de la interfaz. La nueva conciliación es un registro independiente: vuelve a validar período, rango y saldo inicial GL; se puede reutilizar el mismo rango si no contradice un cierre anterior. El registro cancelado y sus matches desvinculados quedan disponibles para consulta como historial auditable. Una conciliación cerrada no se puede cancelar ni reiniciar desde este flujo.

## Permisos sembrados

Permiso `conciliacion_bancaria` con acciones separadas: `read_all`, `read_one`, `create`, `read_candidates`, `add_line`, `match`, `unmatch`, `close`, `cancel`. La definición agrega estas acciones al seed global; cada rol debe recibir explícitamente las que requiera.

## Tablas / snapshots

- `conciliaciones_bancarias`: rango, apertura/cierre, actores, estado, snapshots de cuenta bancaria, cuenta GL, divisa y período, saldo GL de apertura al crear el borrador; además guarda al cierre saldo GL inicial/final, tránsito, saldo banco ajustado y diferencia calculada.
- `partidas_extractos_bancarios`: renglones manuales del extracto y usuario que los registró.
- `conciliaciones_bancarias_matches`: una relación por línea GL vinculada a la partida del extracto y sus snapshots; desvincular marca todas las relaciones del grupo con usuario y fecha, sin eliminarlas.

Los FK usan `RESTRICT`, hay índices únicos parciales para una abierta por cuenta y para cada línea GL activa, y checks de estado/fechas/desvinculación. Los grupos se crean y desvinculan bajo el lock de la conciliación y la partida. Crear, cerrar y cancelar adquieren locks en el orden `CuentaBancaria → ConciliacionBancaria → PeriodoFiscal`; el cierre vuelve a comprobar que la conciliación siga asociada a la cuenta bloqueada y usa el snapshot bajo ese lock. Cierre y escrituras GL de la cuenta usan el mismo advisory lock transaccional por cuenta GL; cambios de fecha, estado, validación, importe, cuenta y borrado esperan el lock y, al adquirirlo, se rechazan si tocarían un rango ya cerrado.

## Límites conocidos del primer slice

- Sin CSV, conexión bancaria ni importación automática.
- Sin monedas extranjeras, tasas, comisiones ni diferencias cambiarias.
- Sin reglas de matching por cercanía, tolerancia o heurística: solo importe firmado exacto y selección humana.
- Sin asientos automáticos ni asientos de ajuste; cualquier diferencia bloquea el cierre y reporta su importe.
- Sin reapertura de conciliación cerrada.
- No hay edición o eliminación directa de partidas ya registradas. Para corregir una captura en una conciliación abierta, se cancela con motivo obligatorio y se crea una nueva; se conserva el historial de la cancelada. Las conciliaciones cerradas no tienen flujo de cancelación o reapertura.
- La protección de modificaciones GL cubre los callbacks Rails normales; SQL directo o `update_all` no se intercepta.
- El flujo de conciliación está disponible desde la interfaz de usuario; requiere permisos `conciliacion_bancaria` asignados al rol.

## Cierre FX e historia

Una conciliación FX abierta conserva la identidad de cuenta/divisa, la tasa de apertura y la versión publicada de la política. El cierre valida esos snapshots aunque cambie la marca de moneda principal del catálogo; no reclasifica el registro con la configuración actual. Una conciliación nueva sigue requiriendo una divisa extranjera activa. Los cambios en la identidad bancaria o GL y las tasas históricas ausentes bloquean el cierre.

Los cierres FX conciliados, sin tránsito pendiente, sirven como fuente de tasas y saldos históricos para el [EFE](reportes-contables.md). El reporte verifica nuevamente su correspondencia con el mayor.
# Importación de extractos

POST `/conciliaciones_bancarias/:id/importar_partidas` requiere permiso `conciliacion_bancaria.add_line`. Enviar `csv` UTF-8, `request_key` único por lote y `confirmar` booleano. El encabezado es `fecha,referencia,descripcion,monto`; fechas ISO y montos firmados con punto decimal y hasta dos decimales. Límite: 1 MB y 1000 filas.

Con `confirmar: false` se devuelven `valido`, `filas` con errores por fila y `errores` generales. Confirmar vuelve a validar bajo lock y guarda todas las partidas en una transacción, con archivo y huella históricos. Un reintento con la misma clave y archivo devuelve el lote existente; una clave con otro archivo se rechaza. Las partidas importadas no se eliminan. No se realizan emparejamientos ni asientos.
# Tránsitos locales

GET y POST `/conciliaciones_bancarias/:id/transitos` consultan y registran clasificaciones de líneas GL con permiso read_one y add_line respectivamente. POST requiere `detalle_asiento_contable_id`, `tipo` (cheque_pendiente o deposito_transito), `motivo` y `request_key`. No crea asientos. GET devuelve `habilitado` y `candidatos`; una línea arrastrada puede emparejarse mediante el endpoint match existente cuando aparezca en el extracto siguiente.

El cierre local exige clasificar todas las líneas GL sin match. El saldo inicial del extracto más los tránsitos históricos debe coincidir con el mayor. Los tránsitos resueltos dejan de sumar al saldo ajustado. Se conservan motivo, actor y valores históricos; las conciliaciones FX mantienen su contrato actual.

## Identificación de comisiones e intereses

GET `/conciliaciones_bancarias/:id/partidas/:partida_id/cargos_candidatos` requiere
`conciliacion_bancaria.read_candidates`. Devuelve líneas de asientos manuales
validados que coinciden exactamente con el extracto local y tienen una
contrapartida nominal compatible según su clasificación financiera vigente.
El usuario prepara y aprueba el asiento por el flujo existente.

POST `/conciliaciones_bancarias/:id/partidas/:partida_id/identificar_cargo` requiere
`identificar_cargo` y `match`. Enviar `tipo` (comision o interes),
`detalle_asiento_contable_id`, `motivo` y `request_key`. Se registra la
identificación y el match en una transacción, sin crear asientos. Repetir la
misma solicitud devuelve la evidencia existente. La partida incluye
`cargo_bancario`. No se permite desvincularla individualmente; la cancelación
de la conciliación abierta conserva la identificación y el historial.

## Tránsitos FX

La conciliación FX usa los mismos endpoints de tránsitos. Cada candidato requiere
evidencia monetaria del asiento con la divisa del banco y tasa de la fecha del
libro. Se conservan monto funcional, monto firmado en divisa, tasa y fecha.
El cierre exige clasificar todo movimiento pendiente, excluye las revaluaciones
y arrastra las líneas anteriores por su valor histórico. La revaluación sigue
la política FX publicada. El cierre guarda cobertura versión 2; un cierre FX
anterior sin esa evidencia requiere revisión contable antes de continuar.
