# Contrato de cobro de recibos de ingreso

`POST /recibos_ingresos` (`RecibosIngreso.create_update_recibo`). El backend es la autoridad del cobro:
`CobroValidator` (app/services/cobro_validator.rb) valida **dentro de la transaccion y bajo los locks**
(clientes por id -> facturas por id -> secuencia del recibo) y antes de escribir nada. La mora automatica se
recalcula con `MoraCalculator` (BigDecimal) usando el balance bajo lock, el vencimiento y el historial de pagos
persistido (desempate por id del recibo, igual que el frontend). La anulacion usa el mismo orden de locks.

## Campos requeridos (sin compatibilidad hacia atras, salvo cliente anterior en empresa sin mora)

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

- `usa_mora` se valida en el servidor (ver la seccion de configuracion de mora).
- No hay un permiso especifico para la mora personalizada (ver Autorizacion del cobro): no se valida aparte.
- La edicion de un recibo existente (`id` en el cuerpo) no esta soportada por el flujo de validacion.

## Campos que el servidor define o no admite (`cobro_invalido`)

- `fecha_equivalente` en el cuerpo del recibo: la fecha la define el servidor (evita fijar una base de mora futura).
- `id` en el recibo o en cualquier detalle: la edicion de recibos no esta soportada; anule y cree uno nuevo.
- `detalle_recibos` que no sea un arreglo no vacio de objetos.
- `cliente_id` y `cabecera_factura_id` deben ser enteros positivos estrictos (entero o texto de solo digitos sin ceros a la izquierda ni espacios); `12.0`, `"12 "`, `"012"` y `"12abc"` se rechazan. Se normalizan una sola vez antes de bloquear y el mismo entero se usa en todo el flujo.

`mora_enviada` (en `mora_discrepancia`) es la mora aplicable que envio el cliente, para comparar con `mora_servidor`.

## Despliegue y rollback

Orden unico, matriz de compatibilidad, rollback, requisitos de Firebase, permisos, checklist y condiciones de parada: **`docs/despliegue-mora.md`** (fuente canonica; no se repite aqui). En una linea: **backend primero y frontend despues** (el FE no se publica hasta tener el BE desplegado y verificado). Datos de contrato que si se documentan aqui:

- Restriccion nueva del BE: 403 sin `recibo_ingreso_create/_update/_destroy/_revertir_recibo` (el BE viejo no controlaba permisos). Quien queda afectado y el diagnostico de solo lectura: seccion 10 de `docs/despliegue-mora.md`.
- `updateSecuencias` incrementa por `tipo_factura_id` bajo lock (el BE viejo lo hacia por `id` de la fila): ver `docs/secuencias-preflight.md`.

## Decision intencional: balance del cliente del recibo vs. pantalla de cobros

Decision aceptada del dueño; no es un defecto y **no se unifica** sin nueva decision. El recibo muestra el `balance_cliente` autoritativo calculado por el BE (balance real del cliente despues del cobro, solo capital: la mora no se suma). La pantalla de cobros muestra "Faltando" con el pendiente **incluyendo la mora** de las otras facturas del cliente. Ejemplo: capital 15,000.00 + mora 74.20 -> el recibo imprime 15,000.00 y la pantalla muestra Faltando 15,074.20. Detalle en la seccion 11 de `docs/despliegue-mora.md`.

## Reporte de cuentas por cobrar con mora

`GET custom/cuentas_cobrar` con `tipo` por_cliente e `include_mora` calcula la mora por factura con `MoraCalculator` (BigDecimal) usando el balance actual, `fecha_vencimiento`, los pagos (`detalle_recibos` con id de recibo) y la fecha de hoy del servidor. Respuesta: por factura `total_mora` y `total_calculado`; totales `mora` y `total_general` (suma de las filas). Facturas con balance 0, vencimiento nulo/invalido o sin pagos no generan mora ni error.

- `porcentaje_mora`: 0, 1, 1.5 o 2 (defecto 2); otro valor => 409 `porcentaje_mora_invalido`. Es un parametro del reporte, no una configuracion de empresa.
- Solo `por_cliente` calcula mora. `usa_mora` vive en Firebase y el backend la valida (409/503, ver arriba); el FE no pide mora si esta desactivada.
- Respuesta con mora: ademas del subtitulo, expone `porcentaje_mora` (numero, el usado) y `fecha_calculo_mora` (ISO `aaaa-mm-dd`, la fecha del servidor con la que se calculo). Sin mora no se envian. El PDF y el Excel del FE muestran «Porcentaje de mora mensual» y «Fecha de calculo de mora» con esos valores; un FE anterior los ignora.
- Limitacion conocida: el reporte filtra por fecha de emision y usa el balance actual (no reconstruye el balance a la fecha `hasta`); el subtitulo declara "Mora X% calculada al <hoy> con el balance actual".

## Configuracion de mora (`usa_mora`) validada por el servidor

El servidor conoce `usa_mora` sin duplicar la fuente de verdad: lee `Empresas/<empresa>/general_configuration/app` con `FirebaseConfigurationService#general_boolean` (reutiliza credenciales y lectura existentes) a traves de `MoraConfiguracion`.

- Empresa: la define la instalacion con la variable de entorno `FIREBASE_EMPRESA_ID` (el backend no tiene otra fuente autoritativa: `ALMACEN` solo nombra la base de datos). La cabecera `X-Empresa-Id` del cliente solo se compara: si difiere, `503 configuracion_mora_no_disponible`; nunca elige la configuracion. Sin la variable (o invalida) => `503 empresa_no_configurada` en cobro y en reporte con mora, sin escribir.
- `true`/`false` booleanos son un valor. Campo `usa_mora` ausente en un documento de empresa que existe => `false` (sin mora, como el FE). De otro tipo, documento inexistente, error de red/credenciales o empresa no identificable => `503 configuracion_mora_no_disponible` (cobro y reporte), sin escribir: nunca se interpreta como habilitada ni deshabilitada.
- Respuesta 503: conserva el HTTP y el `codigo` y agrega `data.motivo` (`empresa_no_configurada`, `empresa_no_corresponde`, `mora_no_definida` = documento inexistente o usa_mora con tipo invalido, `servicio_no_disponible` = Firebase caido, lento o credenciales) y `data.reintentable` (solo `servicio_no_disponible`). El mensaje es para el usuario final y no incluye variables, causas ni "Intente de nuevo" en errores permanentes; el detalle tecnico va solo al log del servidor. Un cliente anterior que ignore `motivo` sigue funcionando (mismo HTTP/codigo).
- Cache negativa (4 s): su TTL corre desde que termina la lectura fallida. Con Firebase lento (timeouts open 10 s / read 20 s) contarlo desde antes de leer lo dejaba vencido de entrada; ahora el reintento inmediato responde 503 sin volver a esperar el timeout y conserva el `motivo` (un error permanente repetido sigue siendo `mora_no_definida`, no reintentable). Pasado el TTL se reintenta. El TTL positivo (15 s) cuenta desde el inicio de la lectura, como antes. Los timeouts no se modificaron.
- Cache de proceso por empresa, TTL 15 s para lecturas exitosas y 4 s para fallos (cache negativa: evita golpear Firebase en cada intento; tras el TTL se reintenta y un fallo jamas se interpreta como true/false). No se reutiliza el token de Google entre lecturas (cada lectura crea el servicio): solo la cache negativa mitiga la carga. Invalidacion explicita al guardar la configuracion (`FirebaseConfigurationService#update`). Con varios procesos la invalidacion solo alcanza al proceso que guarda; el TTL acota el resto.
- La lectura de red ocurre en `create_update_recibo` ANTES de abrir la transaccion y los locks. No se re-verifica bajo lock ni se usa token de version: un cambio entre la lectura y el commit (milisegundos) no invalida un cobro que el usuario confirmo con la configuracion vigente al iniciarlo; no es proporcionado bloquear con una llamada de red.

Contrato del recibo: `usa_mora` (booleano estricto) es obligatorio cuando la empresa usa mora; ausente => `contrato_desactualizado`. **Excepcion (cliente anterior al contrato)**: si la empresa NO usa mora (`usa_mora=false` o sin definir en Firebase) y la solicitud no trae `usa_mora`, el cobro se acepta sin campos de mora ni `fecha_calculo` (se valida existencia, pertenencia, disponibilidad, deposito <= balance y totales; con mora > 0 responde `mora_deshabilitada`). Un `usa_mora` presente pero no booleano sigue siendo `contrato_desactualizado`. Respuestas 409 con `data.codigo`:

- `configuracion_mora_cambio`: `usa_mora` enviado distinto del servidor; `data.usa_mora_servidor` trae el vigente. El FE refresca su configuracion, recarga facturas y pide confirmar de nuevo.
- `mora_deshabilitada`: con la mora deshabilitada, `mora`, `mora_aplicable` o `porcentaje_mora` (automatica) > 0 en el recibo o en un detalle. Con mora habilitada rige el flujo de validacion normal.

Reporte de cuentas por cobrar: con `include_mora` y la mora deshabilitada responde `409 mora_deshabilitada` (se rechaza en vez de ignorar para no entregar un reporte distinto al pedido); sin certeza de la configuracion, `503 configuracion_mora_no_disponible`. El FE no pide mora si `usa_mora` es false.

## `balance_cliente` del recibo: lo define el servidor

Semantica (verificada en el codigo): `recibos_ingresos.balance_cliente` es el **balance del cliente DESPUES del cobro**, es decir el
valor persistido de `clientes.balance` una vez descontado el capital (`deposito`) de cada detalle. La mora no se resta del balance del
cliente (solo el capital), por lo que un cobro solo de mora deja el balance igual. Se usa la convencion existente de
`Cliente.nuevo_balance_cliente` (truncado a 2 decimales); no se unifica con el half-up de mora/factura. El perdon de saldos menores a
RD$1 aplica solo a la factura, no al balance del cliente.

- Se calcula en `RecibosIngreso.create_update_recibo`, en la misma transaccion del cobro, despues de aplicar todos los detalles y bajo el
  lock del cliente (el mismo que toma `ajustarBalanceCliente`): `Cliente.where(id:).pick(:balance)`.
- El valor que envie el cliente se **ignora siempre** (negativo, enorme, texto, nulo o ausente): no hay error por discrepancia, para no
  romper a un front antiguo que todavia lo envia. El front nuevo ya no lo envia.
- La respuesta del `POST /recibos_ingresos` devuelve el valor confirmado en `data.recibo.balance_cliente` (mismo valor que se persiste y
  que el balance real del cliente tras el cobro). Un cobro concurrente del mismo cliente se serializa por el lock: cada recibo guarda el
  balance que ese cobro dejo, y el ultimo coincide con el balance final.
- Ante un fallo se revierte todo, incluido el recibo; no hay valor confirmado.
- Cobros previos a este cambio conservan el valor historico que envio el cliente (no se reescribe historia).

## Autorizacion del cobro

`POST /recibos_ingresos` exige sesion valida (`validateUserIsLogging!`) y el permiso `recibo_ingreso_create`; `PUT/PATCH` exige `recibo_ingreso_update` (permiso + accion de `User#get_permisos`, como el resto del sistema: seedConstantes define `recibo_ingreso` con acciones create/update). Sin el permiso `403` y no se escribe nada; la autorizacion se evalua antes de buscar el recibo. El route guard del FE abre el formulario con cualquiera de create/read_one/update/destroy, pero el cobro es una creacion: un rol que solo tuviera read_one/update/destroy ya no puede cobrar y requiere `create`. No existe un permiso especifico para mora personalizada y no se inventa uno: quien puede cobrar puede usarla (acepta cualquier valor >= 0 si la mora esta habilitada). Limitacion residual: cualquier usuario con permiso de cobro puede condonar mora; restringirlo requiere una decision de negocio (nuevo permiso). Riesgo de despliegue: la base debe tener cargados esos permisos (los mismos que usa el FE para el menu).

## Requisitos de despliegue / preflight de la configuracion de mora

1. Definir `FIREBASE_EMPRESA_ID` en cada instalacion (el mismo valor que `firebase_empresa_id` del FE). Sin ella los cobros y el reporte con mora responden 503 `empresa_no_configurada`. No copiar secretos al repositorio ni a los logs.
2. El documento `Empresas/<empresa>/general_configuration/app` debe existir. `usa_mora` booleano (`booleanValue`); si el documento existe sin ese campo se asume `false` (no hay que escribirlo para desplegar). Un documento inexistente o un valor de otro tipo responde 503 `configuracion_mora_no_disponible` y BLOQUEA los cobros: decision intencional. Excepcion conocida: en las compilaciones cuyo `default_config` trae `usa_mora=true` (p. ej. agrodemi), el FE fusiona ese valor por defecto y lo sincroniza a Firebase al iniciar sesion; hasta entonces el BE ve la clave ausente (= false). Es fail-closed (409 sin escribir) y se corrige solo al primer inicio de sesion del FE nuevo y tras la cache de 15 s. Verificar antes del despliegue (solo lectura) que las empresas de esas compilaciones tengan la clave.
3. Compatibilidad con el FE: el FE trata ausente como `false` (`usa_mora === true` habilita) y el servidor hace lo mismo: documento existente sin la clave `usa_mora` => empresa sin mora. Siguen siendo NO DISPONIBLE (503): documento inexistente, valor presente que no es booleano y errores de lectura.
4. Los permisos `recibo_ingreso_create` / `recibo_ingreso_update` (y `_destroy` / `_revertir_recibo` para borrar y anular) deben estar asignados, por decision del operador, a los roles que cobran y anulan hoy: seccion 10 de `docs/despliegue-mora.md`.
5. Credenciales de servicio de Firebase disponibles para el backend (las mismas que ya usa la configuracion).

## Anulacion de recibos: movimientos posteriores y saldos menores a RD$1

Semantica verificada en el codigo: las notas de credito/debito modifican el balance de la factura de forma INCREMENTAL (`agregar_nota_a_cabecera_factura`: credito resta, debito suma) y el del cliente, y no crean detalle de recibo. Antes, la anulacion restauraba `balance_anterior_factura` (el balance guardado al cobrar) y por tanto BORRABA las notas posteriores (100,000 -> recibo 10,000 -> NC 5,000 -> anular daba 100,000 en vez de 95,000).

Ahora la reversion es incremental sobre el estado actual, bajo los mismos locks (cliente -> facturas por id -> secuencia): `balance = balance_actual + capital cobrado + residuo perdonado`. Al cliente solo se le devuelve el capital (el cobro solo le resto el deposito). Escenarios probados: A (NC posterior) 95,000; B (ND posterior) 105,000; varias notas; multi-factura; C (otro recibo posterior sobre la factura: se rechaza la anulacion del primero, sin pisar el segundo; anulando en orden inverso todo vuelve a 100,000).

Salvaguardas (409, sin cambios): el balance resultante no puede ser negativo ni exceder `total_factura - NC + ND` vigentes; una factura anulada (estado false, nota de credito total) no permite anular el recibo. Siguen vigentes: solo el ultimo recibo de cada factura, cuadre del dia y rollback total ante cualquier fallo.

Decision de negocio pendiente: se permite anular un recibo aunque existan notas posteriores sobre la factura (se conservan). Si contabilidad prefiere bloquearlo, es una regla adicional en `puedeAnular`.

Regla de saldos menores a RD$1: `payFactura` guarda balance 0 si el resultado del cobro es < 1 (y marca pagada). `git log -S` solo la encuentra en el commit inicial importado ("solucionando problemas con git"): no hay evidencia de su origen; se CONSERVA (coherente con los filtros `balance >= 1` de listados y reportes). Efecto en la anulacion: el detalle guarda `balance_factura` sin redondear a 0, de ahi se recupera el residuo perdonado r (0 < r < 1) y se devuelve junto al capital, de modo que la factura vuelve exactamente a su balance previo (p. ej. 1000.40 -> cobro 1000 -> 0 -> anular -> 1000.40). El cliente conserva el residuo durante todo el ciclo (el cobro solo le resta el deposito), por lo que no se crean ni se pierden importes. Casos probados: 0.00, 0.01, 0.40, 0.99, 1.00, 1.01. Pendiente de negocio: el residuo perdonado queda en el balance del cliente aunque la factura figure en 0.

## Anulacion: matriz verificada y rechazos conservados (Fase 17)

La reversion incremental (`balance = balance_actual + capital + residuo perdonado`; al cliente solo el capital) no se modifico. Se
verifico con la semantica real de las notas (`agregar_nota_a_cabecera_factura`) en `test/services/anulacion_notas_test.rb` y
`anulacion_recibo_test.rb`: caso A (100,000 -> recibo 10,000 -> NC 5,000 -> anular = 95,000), caso B (ND = 105,000), varias notas,
multi-factura (con nota o recibo posterior en una sola), solo mora, capital + mora, mora personalizada con condonacion (0 y parcial),
residuos < RD$1, doble anulacion (secuencial y concurrente), cobro/anulacion concurrentes y fallo intermedio con rollback total.

Rechazos que SE CONSERVAN (HTTP 409, sin cambios parciales, el recibo no se muestra como anulado):

| Caso | Motivo | Mensaje al usuario |
| --- | --- | --- |
| Recibo posterior sobre alguna factura | Politica conservadora: solo se anula el ultimo recibo de cada factura | "Solo puede anular el ultimo recibo realizado a una factura..." |
| Factura anulada por nota de credito total (`estado` false) | No hay balance de factura al que devolver lo cobrado | "La factura X fue anulada (nota de credito total)... No se realizo ningun cambio." |
| Sobrepago historico (deposito > balance previo) o balance inconsistente | El balance resultante excederia `total - NC + ND` | "...el balance resultante de la factura X (A) excede el maximo permitido (B), posible sobrepago o datos inconsistentes. No se realizo ningun cambio; solicite la revision del administrador." |

Reversion coherente posible, NO habilitada (decision de negocio futura). Para el sobrepago existe una formula matematicamente coherente
(validada con numeros): la factura recibe `min(capital, balance_anterior_factura) + residuo perdonado` y el cliente recibe el deposito
COMPLETO. Con deposito 10,000 sobre una factura de 5,000 restaura 5,000 y el balance previo del cliente exactos; con una NC posterior de
1,000 deja la factura en 4,000 y el cliente en 99,000. Para la factura `estado = false` (NC total), quitar la guarda dejaria factura 0
y cliente 0, tambien consistente. Pero habilitarlo implica **reactivar anulaciones de operaciones historicas con sobrepago** (y
anulaciones sobre facturas anuladas por NC), con efecto en saldos ya cerrados. El dueño decidio **conservar la proteccion** (409) y exigir
revision del administrador. Si en el futuro se decide habilitarlo, las condiciones serian: formula anterior, solo para sobrepago
comprobado (`deposito > balance_anterior_factura`), bajo los mismos locks, con permiso/confirmacion explicita y pruebas con el
control negativo de cada guarda. No esta implementado; el unico cambio de Fase 17 en produccion es el texto de los mensajes. El cobro
actual ya no puede generar un sobrepago (`CobroValidator` rechaza deposito > balance). FE: `lista-recibos` muestra el mensaje del
servidor (interceptor) y siempre recarga la lista tras el intento, sin cambios.

## Autorizacion de borrado y anulacion

- `GET /recibos_ingresos/revertir/:tipo/:id` (anulacion; el FE usa `revertir/by_id/:id` desde la lista de recibos) exige `recibo_ingreso_revertir_recibo` (accion definida en seedConstantes). Riesgo de despliegue: los roles que anulan hoy deben tener esa accion; antes bastaba la sesion.
- `DELETE /recibos_ingresos/:id` exige `recibo_ingreso_destroy` y un recibo con detalles (efecto financiero) responde `409` indicando la anulacion, en lugar de borrar sin revertir saldos. El FE no usa este endpoint. Un recibo sin detalles se sigue pudiendo borrar con el permiso.
