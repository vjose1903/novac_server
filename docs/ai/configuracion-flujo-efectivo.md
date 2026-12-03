# Configuración explícita de efectivo y equivalentes

Esta entrega prepara la definición auditable de las cuentas GL que una empresa clasifica como efectivo o equivalentes. No implementa un estado de flujos de efectivo, no registra asientos y no confirma conciliación ni liquidación bancaria.

## Persistencia y publicación

`ConfiguracionFlujoEfectivo` y sus filas `CuentaEfectivoConfigurada` guardan snapshots versionados por base de datos/empresa. Cada publicación conserva fecha efectiva, motivo y usuario. La versión publicada y sus cuentas son inmutables, incluyendo impedir que se inserten cuentas adicionales en una versión ya publicada; se corrige publicando una versión nueva con fecha posterior. La migración crea restricciones únicas por versión, vigencia y cuenta dentro de la versión, claves foráneas restrictivas y clasificación limitada a `efectivo`/`equivalente`.

`POST /configuracion_flujo_efectivo` recibe `configuracion_flujo_efectivo` con `vigente_desde`, `motivo` y `cuentas: [{cuenta_contable_id, clasificacion, restringida}]`. Requiere sesión, permiso `configuracion_flujo_efectivo.create`, motivo y al menos una cuenta. Una publicación se serializa con advisory lock y debe tener fecha posterior a la última versión. Cada cuenta debe existir, estar activa, ser auxiliar real (`tipo=R`, no control) y no repetirse. No se infiere ni selecciona una cuenta a partir de la descripción, código, cuenta bancaria o plan contable. Cuentas inactivas no se agregan a nuevas versiones; se preservan en snapshots anteriores.

Las filas de cada publicación fijan la clasificación `efectivo` o `equivalente` y una bandera explícita `restringida`. Esta bandera solo identifica la condición; el sistema todavía no aplica tratamiento contable para efectivo restringido.

## Lectura y diagnóstico de configuración

`GET /configuracion_flujo_efectivo?fecha=YYYY-MM-DD` devuelve la versión publicada efectiva a la fecha en `configuracion` y el snapshot más reciente, independiente de esa fecha, en `ultima_configuracion`. También incluye `ultima_vigente_desde` y `proxima_fecha_publicable` para que un cliente pueda iniciar la nueva versión copiando el conjunto más reciente sin perder una publicación futura. `GET /configuracion_flujo_efectivo/diagnostico?desde=YYYY-MM-DD&hasta=YYYY-MM-DD` agrega por cuenta los débitos, créditos, neto de movimiento (débitos menos créditos del intervalo) y última fecha de movimientos de asientos activos validados. Ese neto solo describe actividad del rango; no es saldo inicial, saldo al corte ni saldo conciliado. Excluye asientos anulados/no validados y no consulta balances operativos, saldos iniciales bancarios, formas de pago ni movimientos sin asiento GL validado.

El diagnóstico informa cuentas enlazadas desde cuentas bancarias que no fueron seleccionadas, enlaces múltiples a una cuenta GL sin duplicar la suma, cuentas restringidas, inactivas con movimiento en el rango, sin movimiento en el rango y cuentas bancarias en moneda extranjera. El rango fecha es explícito y las cifras son las del mayor en moneda funcional almacenada; no se realiza conversión de moneda. GET de configuración y diagnóstico se leen con aislamiento `repeatable read` para conservar una vista consistente de cada respuesta compuesta.

La respuesta del diagnóstico incluye el alcance literal: “Diagnóstico del mayor GL; no confirma conciliación ni liquidación bancaria.” La vinculación de una cuenta bancaria a una cuenta GL solo se muestra como referencia; no la agrega automáticamente a la clasificación publicada.

Este endpoint de configuración solo resume actividad del período y no calcula saldo inicial o final. Para un diagnóstico de preparación con saldo GL inicial/movimiento/final, existe `GET /reportes_contables/estado_flujo_efectivo/diagnostico`; su contrato y límites están en [reportes-contables.md](reportes-contables.md). Ese diagnóstico también excluye del cálculo las cuentas bancarias enlazadas que no fueron elegidas explícitamente y bloquea todas las cifras cuando falta configuración vigente, la versión cambia dentro del rango o existen movimientos GL validados sin fecha.

## Permisos y límites

El permiso independiente `configuracion_flujo_efectivo` contiene `read_one` (lectura de configuración y diagnóstico de actividad) y `create` (publicar versión). No hay PUT ni DELETE porque las publicaciones son append-only. No se generan cuentas, defaults, plantillas de asiento ni grupo 7. La configuración alimenta el diagnóstico de preparación documentado en `reportes-contables.md`; este diagnóstico no es un reporte oficial ni confirma conciliaciones bancarias.

La configuración se persiste en tablas ya existentes. La implementación del endpoint de diagnóstico de preparación no requiere migraciones ni cambios de `schema.rb`; su validación operativa en instalaciones nuevas queda pendiente de resolver el schema drift documentado para el repositorio.
