# Despliegue, compatibilidad y rollback de la mora (documento canonico)

Este es el documento canonico del despliegue y la UNICA fuente del orden: **backend primero, frontend despues** (seccion 4). Los demas documentos (`docs/cobros-contrato.md`, `docs/secuencias-preflight.md`, `docs/seguridad-cobros.md`, `docs/testing.md`, y del frontend `docs/ai/10-backend-contracts.md`, `docs/testing.md`) solo apuntan aqui y no repiten el procedimiento. La lista operativa para el dia del despliegue esta en la seccion 12 (checklist final).

Revisiones comparadas, ejecutadas de verdad (no simuladas) con el E2E aislado:

- **FE viejo** `ccb45654c` (antes de la mora) y **BE viejo** `a008f729`, cada uno compilado/servido desde su propio `git worktree`.
- **FE nuevo** y **BE nuevo**: el HEAD de cada repositorio al cerrar la fase.

Cada combinacion se probo con el FE real compilado en Chrome (Playwright), el BE real en Docker (Rails, red sin salida a internet, copia filtrada del repo
sin credenciales), Postgres aislado con datos sinteticos y Firestore sustituido por un emulador local. Los scripts viven en `scripts/compat/` del repositorio
del frontend (`ejecutar.sh` orquesta todo y limpia; `compat-matriz.js`, `rollback.js`, `extras.js`, `migracion.sh`, `permisos.sql`) y reutilizan `scripts/e2e/` (ver `docs/e2e.md` del frontend). El esquema de la BD de las pruebas es el del BE
nuevo (incluye la migracion `20261208000000`): ambos BE funcionaron contra el.

## 1. Matriz de compatibilidad 2x2 (resultados medidos)

Datos: cliente con balance 64,350; factura A 49,350 vencida 6 dias (mora automatica 191.03 al 2%), B 10,000, C 5,000 (cobro sin mora: C con vencimiento futuro).

| Escenario | FE viejo + BE viejo | FE nuevo + BE viejo | FE viejo + BE nuevo | FE nuevo + BE nuevo |
| --- | --- | --- | --- | --- |
| Cobro sin mora (5,000) | 200 | 200 | **409 `contrato_desactualizado`**, nada escrito (solo empresas con mora; con mora deshabilitada el BE nuevo acepta al cliente anterior: 200) | 200 |
| Cobro con mora (49,541.03) | 200, mora enviada aceptada sin validar | 200, sin validar | **409**, nada escrito | 200, mora validada por el BE (191.03) |
| Abono (10,000 que cubre 191.03 de mora) | 200 | 200 | **409** | 200 |
| Mora personalizada | no existe en el FE viejo | 200, mora aceptada sin validar | no existe | 200 |
| Anulacion de recibo con mora | 200 pero **cliente 64,541.03 (+191.03)** | 200 pero **cliente 64,541.03 (+191.03)** | sin recibos (409 los impidio) | 200, cliente 64,350 (correcto) |
| Anulacion de abono con mora | **+191.03** en el cliente | **+191.03** en el cliente | n/a | correcto (64,350) |
| Anulacion de mora personalizada (100) | n/a | **+100** en el cliente (64,450) | n/a | correcto (64,350) |
| Anulacion de cobro sin mora | correcto | correcto | n/a | correcto |
| Impresion (balance del cliente) | "Balance cliente 15,074.20": lo calcula el FE (incluye la mora pendiente de otras facturas) | **no imprime** la linea de balance del cliente (el BE viejo no la devuelve) | n/a | "Balance cliente 15,000.00": lo entrega el BE (autoridad) |
| Listados (recibos, clientes) | 200 | 200 | 200 | 200 |
| Cuentas por cobrar con mora | funciona (mora calculada por el FE) | **falla**: no se genera el PDF; el FE lanza "El servidor no devolvio la mora del reporte. Actualice el servidor e intente de nuevo." | funciona | funciona (191.03 / 49,541.03) |
| Mensaje al usuario | "Recibo creado correctamente." | "Recibo creado correctamente." (sin aviso de que no se valido); CxC sin mensaje visible estable (queda en Reportes sin PDF) | Toast "No se pudo crear el recibo de ingreso" + "La solicitud usa un contrato de cobro desactualizado: falta usa_mora. Actualice la aplicacion." | "Recibo creado correctamente." |
| **Funciona** | si, con el defecto base | cobra, pero sin validacion, sin CxC con mora y sin balance impreso | **no se puede cobrar** (si leer/anular) | si |
| **Riesgo monetario** | **si**: anular recibos con mora infla el balance del cliente (defecto original); ver tambien los riesgos adicionales del BE viejo | **si**: el mismo defecto, ademas la mora no se valida (604.94 incorrecta aceptada y guardada) | **no** (rechazo limpio, sin escribir) | **no** |

Evidencia adicional medida contra los dos BE (misma BD):

- **El BE viejo acepta una mora incorrecta**: cobro con mora 604.94 (la correcta era 191.03) -> 200 y se guarda 604.94. El BE nuevo la rechaza con 409 `mora_discrepancia` sin escribir.
- **Modo de contingencia del BE nuevo (`usa_mora=false` en Firebase)**: cobro sin mora -> 200 y su anulacion -> 200; cobro con mora -> 409 `mora_deshabilitada`.
- La migracion `20261208000000` (indice unico de `secuencia_facturas.tipo_factura_id`) no afecta al BE viejo: cobro y anulacion con el BE viejo funcionaron con el indice unico aplicado.

### Riesgos adicionales del BE viejo (medidos con el mismo script contra ambos BE)

El BE viejo es mas riesgoso de lo que sugiere la anulacion con mora. Mediciones contra la misma BD:

| Operacion | BE viejo | BE nuevo |
| --- | --- | --- |
| Anular un recibo con NC/ND posteriores sobre la factura (escenarios de `escenarios-notas.js`) | **15/18**: la factura queda en 49,350 en lugar de 44,350 (NC posterior), 54,350 (ND posterior) y 48,350 (NC+ND) | 18/18 |
| `DELETE /recibos_ingresos/:id` de un recibo con detalles (el FE no usa DELETE) | **200**: borra recibo y detalles **sin restaurar balances** (factura 4,000 y cliente 63,350 quedan como si el cobro siguiera) | 409, no escribe |
| Sobrepago: cobrar 6,000 a una factura de 5,000 | **200**: la factura queda en 0 y el cliente baja **6,000** (1,000 de mas) | 409 `cobro_invalido`, no escribe |
| Cobrar sin ningun permiso (usuario sin roles / rol solo-ver) | **200** (sin control de permisos) | 403 |
| Anular sin ningun permiso | **200** | 403 |

### Que combinaciones son seguras

- **Seguras para operar**: FE nuevo + BE nuevo.
- Un FE sin la Fase 24 contra el BE nuevo muestra dos notificaciones por error de cobro (la del interceptor y la de la pantalla); el FE con la Fase 24 muestra una sola.
- **Seguras pero sin cobros** (se rechazan sin escribir y con mensaje claro): FE viejo + BE nuevo. Es el estado de una maquina no actualizada cuando se activa el BE nuevo.
- **No seguras para anular ni borrar**: cualquier combinacion con BE viejo. **Con el BE viejo no se debe anular NINGUN recibo (no solo los de mora) ni usar DELETE**: ademas de inflar el cliente por la mora, deja mal el balance de la factura cuando hay NC/ND posteriores y DELETE no restaura nada. Los cobros siguen siendo posibles pero sin validar la mora y sin validar sobrepagos ni permisos. La prohibicion es total y la ventana con BE viejo debe ser la minima.
- El FE nuevo con el BE viejo empeora la experiencia, no el dinero: falla el reporte de CxC con mora y el recibo no imprime el balance del cliente.

## 2. Que falla segun el orden de despliegue

| Orden | Ventana intermedia | Que falla | Riesgo monetario |
| --- | --- | --- | --- |
| **Release del FE antes del BE (PROHIBIDO)** | FE nuevo + BE viejo, hasta que se despliega el BE | No hay validacion de la mora; el CxC con mora falla en las maquinas actualizadas; el recibo no imprime el balance del cliente; el BE viejo infla el cliente al anular recibos con mora | **Si**, silencioso: todo parece funcionar ("Recibo creado correctamente") |
| **BE antes del FE (orden unico)** | FE viejo + BE nuevo, hasta que cada maquina se actualiza | Empresas con mora: las maquinas sin actualizar no pueden cobrar (409 `contrato_desactualizado`, "Actualice la aplicacion"). Empresas sin mora (`false` o sin definir): siguen cobrando sin mora (cliente anterior al contrato). Lectura, listados, CxC y anulacion siguen funcionando | **No** (rechazo explicito, no se escribe nada) |

## 3. Rollback parcial (medido)

| Escenario | Resultado |
| --- | --- |
| **Solo el BE atras** (BE viejo con FE nuevo): cobro hecho con el BE nuevo (cliente 64,350 -> 15,000) y luego anulado con el BE viejo | Facturas restauradas, pero el **cliente queda en 64,541.03 (+191.03)**. El BE viejo no valida la mora y no sabe devolver solo el capital. **No es un rollback valido para operar**: con el BE viejo no se debe anular ningun recibo ni usar DELETE (ver riesgos adicionales). |
| **Hacia adelante**: cobro hecho con el BE viejo (con mora) y anulado con el BE nuevo | Correcto: el cliente vuelve a 64,350. Volver a desplegar el BE nuevo evita el problema en las anulaciones futuras (no corrige las ya infladas: ver "Que NO hacer"). |
| **Solo el FE atras** (FE viejo con BE nuevo) | Los cobros se rechazan (409) sin escribir; anular, listar y CxC siguen funcionando. Es un modo seguro (no se cobra), no operativo. |
| BE nuevo con `usa_mora=false` | Contingencia valida: se cobra sin mora; los cobros con mora se rechazan (409 `mora_deshabilitada`) y no se escribe. No requiere volver atras el BE ni el FE. |
| Migracion `20261208000000` (medida en BD aislada propia) | Con duplicados sembrados: aborta (rc=1, mensaje "No se creo el indice unico"), **huella de la tabla identica**, el indice sigue no unico y la version no queda aplicada. Sin duplicados: aplica (indice unico). Insertar un duplicado despues falla con `duplicate key`. `down` restaura el indice no unico con los datos intactos. |
| BE viejo: secuencia del recibo | El BE viejo busca la secuencia del recibo por `id = 17` (no por tipo). Si la fila del tipo 17 tiene otro id, el cobro responde 500. No se volvio a medir en esta fase (verificado antes, fase 18); comprobarlo con la consulta 1 de `docs/secuencias-preflight.md` antes de volver el BE. |

## 4. Orden unico de despliegue: backend primero, frontend despues

**Orden:** respaldo y preflight -> **pausar cobros** -> migracion -> **BE nuevo** (verificado) -> **publicar el FE y actualizarlo en todas las maquinas**. La configuracion de cada empresa se conserva tal cual esta (no hay que poner `usa_mora=false` ni `true` como paso de despliegue). No hay orden alterno. Empresas sin mora (`false` o sin definir): el FE viejo sigue cobrando con el BE nuevo (modo cliente anterior, seccion 9). Empresas con mora (`true`): una maquina con FE viejo recibe 409 `contrato_desactualizado` (sin escribir) hasta que se actualice. Lo que se midio son las ventanas intermedias de la matriz 2x2 de compatibilidad (secciones 1 a 3), no la secuencia completa de despliegue.

Por que (evidencia medida en las secciones 1 a 3):

1. Si el FE se publicara antes, la ventana FE nuevo + BE viejo no bloquea nada y **parece correcta**, pero acepta moras y sobrepagos sin validar, no controla permisos, infla o descuadra balances al anular y rompe el CxC con mora: el fallo es silencioso. Con el BE primero, la ventana FE viejo + BE nuevo falla de forma **explicita, sin escribir y con un mensaje que dice que hay que actualizar**.
2. El efecto del BE primero es disponibilidad (maquinas sin actualizar no cobran), no dinero; se acota actualizando las maquinas inmediatamente despues. El efecto de publicar el FE antes del BE es dinero y no es visible.
3. La migracion es compatible con ambos BE, de modo que no impone orden respecto al BE (ver seccion 12, punto de migraciones).
4. Mientras el BE viejo siga activo: **no anular ningun recibo ni usar DELETE**. Puede requerirse **suspender los cobros durante toda la transicion** (desde el paso 6 hasta el 12 del procedimiento de la seccion 6).

### Regla firme sobre la publicacion del FE

El FE se distribuye con `electron-updater` (`electron/auto-update.ts`, `src/app/core/services/electron/app-update-ui.service.ts`):

- `autoDownload = false` y `autoInstallOnAppQuit = false`: nada se descarga ni se instala solo.
- Se comprueba si hay version nueva en **cada arranque** de la aplicacion (`checkForUpdates('auto')` al inicializar); el feed es el de GitHub Releases del repositorio configurado en `electron/update-config.json` (`provider: github`).
- Al detectar una version nueva el FE muestra un aviso modal con "Cancelar" y "Actualizar". Solo si el operador pulsa "Actualizar" se descarga y, al terminar (`update-downloaded`), la aplicacion se cierra e instala. Puede cancelar y seguir trabajando con la version vieja.
- Por tanto, **publicar la release crea el aviso en todas las maquinas** en cuanto se abran. **REGLA FIRME: no publicar la release del FE hasta tener el BE nuevo desplegado y verificado** (pasos 8 y 9 del procedimiento). Una maquina que cancele el aviso queda con el FE viejo y recibe 409 `contrato_desactualizado` sin escribir hasta que actualice.
- Si la release ya se publico antes del BE: desplegar el BE ese mismo dia y **prohibir anular recibos y usar DELETE** hasta entonces (el BE viejo no es seguro para anular).

## 5. Configuracion de produccion que debe verificar el operador (solo lectura; no se ejecuto contra produccion)

1. **Variables del BE** (ninguna esta en `docker-compose.yml` ni en `docker-compose.prod.yml`: se definen en el entorno del contenedor del BE, por el mecanismo que use la instalacion):
   - `FIREBASE_EMPRESA_ID`: obligatoria. Sin ella, cobro y reporte responden 503 `empresa_no_configurada`. Debe ser el id del documento de la empresa en Firestore (`Empresas/<id>/general_configuration/app`); el operador lo toma de Firebase, no se inventa. Detalle de requisitos y mensajes: seccion 9.
   - `FIREBASE_PROJECT_ID`: **si no se define, el BE usa por defecto `novac-pc-configuration`** (`FirebaseConfigurationService`). El operador debe fijarla explicitamente con el proyecto de produccion y comprobar que coincide con el del FE. (Analogamente `FIREBASE_STORAGE_BUCKET` para los logos.)
   - `GOOGLE_APPLICATION_CREDENTIALS` ya esta en los compose y apunta a `secrets/firebase-service-account.json` montado de solo lectura.
2. `usa_mora` en ese documento: booleano (`true`/`false`). Si el documento existe pero **no trae el campo**, la empresa se trata como sin mora (igual que el FE). Un string, entero o `null` produce 503 `configuracion_mora_no_disponible` con motivo `mora_no_definida` (ver seccion 9). La lectura se cachea 15 s si es valida y 4 s si falla: un cambio de `usa_mora` tarda hasta 15 s en aplicarse en el BE. **Importante**: el FE (incluido el viejo) lee `usa_mora` de la configuracion para decidir si calcula y muestra la mora; no cambiarlo mientras haya maquinas cobrando (ver paso 9).
3. **Entorno Rails de produccion**: `docker-compose.yml` (por defecto) fija `RAILS_ENV=development` y `docker-compose.prod.yml` fija `production`. En `development` `ApplicationController` **no registra `validateUserIsLogging!`** (no exige sesion). Confirmar que produccion corre con `docker-compose.prod.yml`/`RAILS_ENV=production`: una peticion sin sesion a `GET /recibos_ingresos` debe responder 401, no datos.
4. **Permisos (restriccion NUEVA)**: el BE nuevo exige `recibo_ingreso_create` (POST), `recibo_ingreso_update` (PUT/PATCH), `recibo_ingreso_destroy` (DELETE) y `recibo_ingreso_revertir_recibo` (anular) y responde 403 sin ellos; el BE viejo no controlaba permisos (medido: cobrar y anular respondian 200 a cualquier usuario autenticado, incluso sin roles). Las lecturas no piden permisos. Quien queda sin acceso, la consulta de diagnostico de solo lectura (`scripts/compat/permisos.sql` del FE) y el procedimiento: seccion 10.
5. Migracion `20261208000000` (indice unico de `secuencia_facturas.tipo_factura_id`): ejecutar antes `docs/secuencias-preflight.md` (solo `SELECT`). La consulta 2 debe devolver 0 filas. Si hay duplicados la migracion **aborta sin tocar datos** y el BE actual sigue funcionando; es reversible (`down` restaura el indice no unico) y consiste en reemplazar un indice de `secuencia_facturas`; en la BD de prueba (33 filas sembradas) tardo unos 4 ms, en produccion no se midio (revisar el conteo de filas con la consulta 1 del preflight). Ambos comportamientos (abortar con duplicados y `down`) se midieron en una BD aislada.
6. Tipos de secuencia 15, 16 y 17 existentes (consulta 3 del preflight).
7. Respaldo previo de la BD (ejemplo para el operador; ajustar host, usuario y nombre):

```sh
pg_dump -Fc -h <host> -U <usuario> -d <base> -f respaldo_pre_mora_$(date +%F_%H%M).dump
pg_restore --list respaldo_pre_mora_<fecha>.dump | head   # comprobar que el archivo es legible
```

   Guardar tambien la imagen/etiqueta del BE anterior y el instalador del FE anterior.
8. Verificacion posterior sin datos reales: en **produccion** solo lecturas (login, listados de recibos/clientes, reporte CxC con mora de un cliente existente, 401 sin sesion, ausencia de 503 en los logs) y una revision de la configuracion. Los cobros/anulaciones de prueba se hacen **en una copia restaurada del respaldo en un entorno aparte**, nunca creando ni anulando documentos de prueba en produccion.

## 6. Procedimiento definitivo (15 puntos)

**Antes de tocar nada**

1. Confirmar las revisiones exactas del BE y del FE, la ventana, el responsable y avisar a los usuarios. **No publicar aun la release del FE.**
2. Respaldo de la BD con `pg_dump -Fc`, verificado con `pg_restore --list`; guardar el BE y el FE anteriores para el rollback.
3. Preflight de `docs/secuencias-preflight.md` (solo lectura) y guardar su resultado. **Detener** si la consulta 2 (tipos repetidos) o la 3 (tipos 15/16/17 sin secuencia) devuelven filas, o si la consulta 5 muestra una secuencia menor al maximo emitido.
4. Verificar la configuracion del servidor: `FIREBASE_EMPRESA_ID`, `FIREBASE_PROJECT_ID` con el valor de produccion (el defecto es `novac-pc-configuration`), `RAILS_ENV=production` con `docker-compose.prod.yml` (seccion 5, puntos 1 y 3).
5. Verificar (sin cambiar) que el documento de configuracion de la empresa existe y que `usa_mora` no tiene un tipo invalido; la ausencia del campo equivale a `false` (seccion 9) y ejecutar el diagnostico de permisos de la seccion 10: el operador decide, segun las responsabilidades reales, que roles reciben los permisos (o acepta el 403 para el resto).

**Ventana de despliegue (BE primero)**

6. **Pausar los cobros** en todas las maquinas y prohibir **anular recibos y usar DELETE** desde este punto hasta el 12 (el BE viejo no es seguro para anular; con el BE nuevo si lo es, pero la prohibicion cubre la ventana de transicion). No cambiar `usa_mora` antes de este punto: el FE viejo lo lee y dejaria de calcular mora mientras el BE viejo aun acepta cobros.
7. Aplicar `rails db:migrate` (migracion `20261208000000`). Si aborta por duplicados: **detenerse**, no se toco ningun dato; el BE actual sigue operando; resolver con un procedimiento aprobado fuera de este despliegue.
8. Desplegar el BE nuevo. Comprobar arranque, login, 401 sin sesion, listados y que no hay 503 (`empresa_no_configurada`, `configuracion_mora_no_disponible`) en los logs. Verificar tambien `FIREBASE_PROJECT_ID`/`FIREBASE_EMPRESA_ID` efectivos del proceso.
9. No cambiar `usa_mora`: cada empresa conserva su valor actual. Un cambio posterior tarda hasta 15 s en aplicarse en el BE; una maquina cuyo valor local difiera del servidor recibe 409 `configuracion_mora_cambio` sin escribir.
10. **Publicar la release del FE** (solo ahora: BE verificado) y actualizar **todas** las maquinas (aviso modal -> "Actualizar" -> instala). Comprobar la version de cada una. Una maquina que cancelo el aviso recibira 409 `contrato_desactualizado` y no escribe nada.

**Verificacion y activacion**

11. Humo de solo lectura en produccion: listados, reporte CxC con mora de un cliente existente, balances sin cambios, logs sin 503. El humo con cobros y anulacion se hizo antes en una copia restaurada del respaldo.
12. Reanudar cobros con la configuracion existente. Si algun dia se cambia `usa_mora`, las maquinas con valor local distinto reciben 409 `configuracion_mora_cambio`: es seguro (no escribe); el FE adopta el valor del servidor, recarga las facturas, avisa y el usuario repite el cobro. Reiniciar la aplicacion tambien refresca la configuracion. Supervisar el primer cobro real: balance de la factura y del cliente bajan solo por el capital, la mora queda en el recibo y el recibo imprime el balance del cliente del BE; sin 503 ni 409 inesperados.

**Rollback y cierre**

13. Rollback por escenario, cada uno con su criterio de detencion:
    - Migracion aborta -> no continuar; nada cambio.
    - BE nuevo no arranca o responde 503 por configuracion -> corregir la configuracion (puntos 4 y 5); si no se resuelve, volver al BE anterior **solo con los cobros pausados y sin anular ni borrar ningun recibo** (el BE viejo no controla permisos, sobrepagos ni anulaciones con notas); comprobar antes la consulta 1 del preflight por el id 17.
    - FE nuevo con fallos -> corregir hacia adelante; volver el FE solo bloquea los cobros (409). Para seguir operando sin mora usar `usa_mora=false`.
    - Problema detectado despues de cobrar con mora -> **no volver el BE**; `usa_mora=false` (los cobros con mora se rechazan, los demas siguen) y analizar. Si aun asi se vuelve el BE viejo: prohibicion total de anular y de DELETE hasta volver al BE nuevo; la anulacion con el BE nuevo es correcta incluso para recibos creados con el viejo. Lista de solo lectura de recibos con mora, informativa: `SELECT DISTINCT r.id, r.numero_recibo FROM recibos_ingresos r JOIN detalle_recibos d ON d.recibos_ingreso_id = r.id WHERE d.mora > 0;` (la prohibicion NO se limita a ellos).
14. Registrar versiones, horas, resultados de los pasos 3, 5 y 11 y quien aprobo cada paso.
15. **Que NO hacer**: no ejecutar reconciliaciones ni correcciones historicas de balances; no editar balances, facturas ni recibos a mano; no correr scripts de reparacion ni tocar `secuencia_facturas` salvo el procedimiento aprobado para duplicados; no anular ni borrar recibos con el BE viejo; no cambiar `usa_mora` con cobros en curso; no publicar la release del FE antes del BE; no operar con `RAILS_ENV=development`; no crear ni anular documentos de prueba en produccion; no cobrar con una maquina que muestre "Actualice la aplicacion" (actualizarla).

## 7. Mensajes en el FE

`contrato_desactualizado` (titulo ACTUALIZACION REQUERIDA) y los 503 de configuracion (titulo ERROR, mensaje segun `motivo`: configuracion de cobros / mora invalida / reintentar) se muestran en espanol con UNA sola notificacion por error (el interceptor no duplica los codigos que atiende la pantalla de ingresos); no reenvian ni recargan y liberan `isSubmitting`. El doble envio con el primer POST en vuelo produce un solo POST (verificado con y sin el guard en una copia). `configuracion_mora_cambio` actualiza la configuracion local con el valor del servidor, recarga las facturas y avisa.

## 8. Limites y pendientes

- Se probaron las dos revisiones reales de cada lado, con el FE real en Chrome (tampoco en el Electron empaquetado: solo se probo un harness de Electron con el `main` de prueba) y el BE real en Docker. Firebase siempre emulado; no se probo el Firebase real, ni produccion, ni el instalador/auto-actualizacion del FE (el comportamiento del actualizador se documenta por lectura del codigo, no por ejecucion).
- **No medido**: facturas, conduces y producciones con FE viejo + BE nuevo; concurrencia entre versiones (cobros simultaneos con BE viejo y nuevo); el fallo del BE viejo con la secuencia 17 de otro id (documentado en la fase 18).
- El CxC del FE nuevo con el BE viejo falla sin PDF; el mensaje visible al usuario no se pudo capturar de forma estable (el error queda en consola: "El servidor no devolvio la mora del reporte").
- La mora personalizada solo existe en el FE nuevo (se envio por HTTP con el contrato nuevo, no por la UI).
- El FE actual condiciona la UI: el icono Anular del listado de recibos solo se muestra con `recibo_ingreso_revertir_recibo` y el boton de nuevo cobro con `recibo_ingreso_create` (el BE rechaza igualmente con 403). La matriz 2x2 de la seccion 1 se midio con el FE nuevo de entonces; las fases posteriores solo cambiaron avisos de error y condicionaron esa UI.

## 9. Requisitos de Firebase (para cobrar y para el reporte CxC con mora)

El BE lee `usa_mora` de Firebase antes de abrir la transaccion de cobro y **falla cerrado**: si no puede determinar el valor con certeza, no cobra (503) y no escribe nada.

| Requisito | Detalle | Si falta |
| --- | --- | --- |
| `FIREBASE_EMPRESA_ID` valido | Variable del contenedor del BE. Se define por cliente en `scripts/setup.js` (`FIREBASE_EMPRESA_ID`, `FIREBASE_PROJECT_ID`) y `node scripts/setup.js <cliente>` la escribe en `docker-compose.yml` y `docker-compose.prod.yml`; un cliente nuevo debe agregar sus valores ahi (id del documento `Empresas/<id>` de Firebase). Solo letras, numeros, `_` y `-` (1 a 128). Debe ser igual al `firebase_empresa_id` del FE; el BE ignora el que envie la cabecera `X-Empresa-Id` y solo comprueba que coincida. | 503, motivo `empresa_no_configurada` (ausente o invalida) o `empresa_no_corresponde` (la cabecera difiere) |
| Configuracion de la empresa existente | Documento `Empresas/<FIREBASE_EMPRESA_ID>/general_configuration/app` en el proyecto `FIREBASE_PROJECT_ID`. | 503, motivo `mora_no_definida` |
| `usa_mora` booleano | `true` si la empresa usa mora, `false` si no. Campo ausente en un documento existente = `false` (como el FE). `null`, texto o numero se rechazan. | 503, motivo `mora_no_definida` |
| Credenciales | `GOOGLE_APPLICATION_CREDENTIALS` (ya en ambos compose, apunta a `secrets/firebase-service-account.json` montado de solo lectura) con acceso de lectura a Firestore; `FIREBASE_PROJECT_ID` (por defecto `novac-pc-configuration` si no se define: fijarlo al proyecto de produccion). | 503, motivo `servicio_no_disponible` |
| Conectividad | El contenedor del BE debe alcanzar Google (OAuth y Firestore REST). | 503, motivo `servicio_no_disponible` |

Cache del BE (por proceso y por empresa): una lectura valida se reutiliza **15 s** (`TTL`); un fallo se recuerda **4 s** (`TTL_NEGATIVO`, conserva el motivo) para no golpear Firebase en cada intento. Guardar la configuracion desde la aplicacion invalida la cache. Efecto practico: un cambio de `usa_mora` tarda hasta 15 s en el BE y, tras corregir un fallo, el cobro vuelve a funcionar en hasta 4 s.

### Mensajes que ve el usuario y que hacer

El 503 lleva `codigo` `configuracion_mora_no_disponible` (o `empresa_no_configurada` cuando falta la variable), `motivo` y `reintentable`; el FE muestra un toast ERROR con estos textos y no registra nada:

| Motivo | Mensaje al usuario | Que hacer |
| --- | --- | --- |
| `empresa_no_configurada`, `empresa_no_corresponde` | "El sistema de cobros no está configurado correctamente. Contacta al administrador." | Corregir `FIREBASE_EMPRESA_ID` en el BE y/o `firebase_empresa_id` en el FE (deben coincidir). No se arregla reintentando. |
| `mora_no_definida` | "La configuración de mora de la empresa no es válida. Contacta al administrador." | Crear el documento de configuracion de la empresa o corregir `usa_mora` a booleano si tiene otro tipo; esperar hasta 4 s. |
| `servicio_no_disponible` | "No se pudo consultar la configuración de cobros. Intenta nuevamente en unos momentos." | Reintentar; si persiste, revisar conectividad, credenciales y proyecto en los logs del BE (linea "Configuración de mora"). |

Con la mora deshabilitada (`usa_mora=false` o sin definir) los cobros sin mora siguen funcionando, tambien los de un FE viejo que no envia `usa_mora` (cliente anterior al contrato; con mora > 0 responden 409 `mora_deshabilitada`); uno con mora responde 409 `mora_deshabilitada` y el FE refresca su configuracion.

### Que se verifico y que NO

- Verificado: pruebas del BE con el proveedor de configuracion inyectado (`test/services/mora_configuracion_test.rb`: valores, cache positiva y negativa, motivos, empresa); matriz del E2E contra el BE real con el **emulador de Firestore** y fallos inyectados por un proxy local (`scripts/e2e/matriz-firebase.js` del FE: `usa_mora` true, false, ausente y no booleano, empresa ausente o invalida, caida del servicio).
- **NO verificado: Firebase real** (ni credenciales reales, ni el proyecto de produccion, ni la latencia o cuotas reales). El operador debe comprobar el documento de la empresa y un cobro/reporte reales (seccion 12).

## 10. Permisos de cobro y anulacion (restriccion nueva)

Con el BE nuevo pierden el acceso a cobrar y a anular, **salvo que se les asignen los permisos**: el rol **Vendedor** y el rol **Chofer** sembrados (se siembran sin permisos), el usuario semilla `adm01` (recibe el rol Vendedor), los usuarios **sin rol** y los **roles personalizados** que no incluyan los 4 permisos. El rol Administrador sembrado los tiene. Permisos y alcance:

| Permiso | Efecto |
| --- | --- |
| `recibo_ingreso_create` | POST `/recibos_ingresos` (cobrar); tambien muestra el boton de nuevo cobro en el FE |
| `recibo_ingreso_update` | PUT/PATCH (el servidor no permite editar un recibo; ver `docs/cobros-contrato.md`) |
| `recibo_ingreso_destroy` | DELETE (rechaza recibos con detalles; el FE no lo usa) |
| `recibo_ingreso_revertir_recibo` | Anular recibos; tambien muestra el icono Anular en el FE |

Las lecturas (listados, balances, CxC) **no cambian**: cualquier usuario autenticado. Sin el permiso: 403 y no se escribe nada.

**La asignacion NO es automatica ni la hace este despliegue**: el operador decide segun las responsabilidades reales (quien cobra, quien puede anular). El BE nuevo no otorga permisos por si solo y el script del FE no los asigna.

Procedimiento:

1. **Antes del despliegue** (solo lectura): ejecutar `scripts/compat/permisos.sql` del frontend (`psql -h <host> -U <usuario> -d <base> -f scripts/compat/permisos.sql`; todo va en `BEGIN READ ONLY ... ROLLBACK`). Sus consultas: 0 catalogo (deben salir 4 filas; si no, los permisos no estan sembrados en esa instalacion y debe resolverse antes de activar), 1 matriz por rol, 2 roles a los que les falta alguno, 3 usuarios a los que les falta alguno (con sus roles), 4 usuarios activos sin rol, 5 usuarios activos que si tienen los 4.
2. Decidir con el responsable del negocio que roles/usuarios deben cobrar y anular y asignar los permisos desde la pantalla de Roles de la aplicacion (el script trae una plantilla SQL totalmente comentada, solo como referencia).
3. **Despues del despliegue**: repetir el script y verificar con **un usuario de cada rol** (Administrador, Vendedor, Chofer, un rol personalizado, un usuario sin rol): el que debe cobrar cobra (200); el que no, ve 403 con el mensaje de permiso y el FE no le muestra "Nuevo" / "Anular". Hacerlo en una copia restaurada del respaldo, no creando documentos en produccion.
4. Una maquina con un usuario sin permiso no es un fallo del despliegue: es la restriccion nueva.

## 11. Decision intencional: balance del cliente en el recibo vs. pantalla de cobros

Decision aceptada del dueño. **No es un defecto y no se debe unificar** sin una nueva decision del dueño; si se reporta de nuevo, esta es la referencia.

- El **recibo** (impreso/PDF) muestra `balance_cliente`: la suma de balances pendientes de ventas y preventas activas, no pagadas, con balance >= RD$1 DESPUES del cobro. El BE la calcula en la misma transaccion sin usar `clientes.balance`. Solo capital; la mora no forma parte del saldo.
- La **pantalla de cobros** muestra "Faltando" = capital pendiente + mora de las facturas del cliente cargadas, menos lo que se esta recibiendo; incluye por tanto la mora de otras facturas.
- Ejemplo: capital pendiente 15,000.00 y mora de 74.20 en otras facturas -> el recibo muestra **Balance cliente 15,000.00** y la pantalla muestra **Faltando 15,074.20**. Las dos cifras responden a preguntas distintas y ambas son correctas.
- Con el FE anterior a la mora el recibo imprimia 15,074.20 (lo calculaba el FE); con un BE anterior, el FE nuevo omite la linea (ver matriz de la seccion 1).

## 12. Checklist final del operador (un solo lugar)

Leyenda: **[AUTO]** ya automatizado y ejecutado en esta fase de pruebas (suites, arnes E2E con navegador, emulador de Firestore, matriz de compatibilidad, pruebas de concurrencia del BE); **[OPERADOR]** debe verificarlo el operador en su entorno; no hay evidencia previa. **No esta probado**: Firebase real, DGII real, instaladores Electron, auto-actualizacion real, Windows, impresion nativa.

**Antes**

- [ ] [OPERADOR] Respaldo con `pg_dump -Fc` y `pg_restore --list` (seccion 5 punto 7); guardar el BE y el instalador FE anteriores.
- [ ] [OPERADOR] Variables del BE en el entorno del servicio: `FIREBASE_EMPRESA_ID`, `FIREBASE_PROJECT_ID`, `GOOGLE_APPLICATION_CREDENTIALS` (ya en compose), `FIREBASE_STORAGE_BUCKET` (logos) y `RAILS_ENV=production` con `docker-compose.prod.yml` (con `docker-compose.yml` el entorno es `development` y no se exige sesion). Una peticion sin sesion a `GET /recibos_ingresos` debe dar 401. [AUTO: la condicion de `validateUserIsLogging!` esta probada; no se arranco el entorno production]
- [ ] [OPERADOR] Firebase (seccion 9): documento de la empresa existente y `usa_mora`, si esta presente, de tipo booleano (ausente = sin mora; no hace falta escribirlo). En compilaciones con `default_config` `usa_mora=true` (agrodemi), confirmar que la clave exista o se sincronice al primer inicio de sesion del FE nuevo. [AUTO: comportamiento con emulador; NO Firebase real]
- [ ] [OPERADOR] Permisos (seccion 10): ejecutar `scripts/compat/permisos.sql`, decidir y asignar. [AUTO: script probado en solo lectura contra una BD aislada con el esquema real]
- [ ] [OPERADOR] Preflight de secuencias: `docs/secuencias-preflight.md`. Detener si la consulta 2 (tipos repetidos) o la 3 (tipos 15/16/17 sin secuencia) devuelven filas, o si la 5 muestra una secuencia menor al maximo emitido. [AUTO: sintaxis validada solo en BD aislada]
- [ ] [OPERADOR] Confirmar que la release del FE **no esta publicada** todavia.

**Migraciones.** Solo hay una desde la version anterior del BE: `20261208000000_add_unique_index_to_secuencia_facturas_tipo_factura.rb` (indice unico de `secuencia_facturas.tipo_factura_id`). `run_server.sh` y `.update_novac.sh` **no ejecutan migraciones**: correrla explicitamente. Con el helper del repo: `node scripts/start.js -p -e migrate` (`scripts/start.js`, tabla `rakeCommands`: ejecuta `rake db:migrate` en el contenedor del cliente actual; `-e migrate-status` muestra el estado; comprobar que el contenedor resuelto sea el de produccion). Alternativa, como ejemplo: `docker compose -f docker-compose.prod.yml exec <servicio> bundle exec rails db:migrate`, donde `<servicio>` es el nombre del servicio del BE en el compose del cliente. Es **reversible** (`down` restaura el indice no unico sin tocar datos) y **aborta sin tocar datos** si hay tipos repetidos. Es compatible con el BE viejo y el nuevo, asi que puede aplicarse antes o despues de actualizar el BE; el procedimiento la ubica antes. [AUTO: medida en BD aislada con y sin duplicados, up/down]

**Ventana (orden unico: seccion 4; pasos detallados: seccion 6)**

- [ ] [OPERADOR] **Suspender los cobros** en todas las maquinas y prohibir anular recibos y usar DELETE hasta el paso final.
- [ ] [OPERADOR] Migracion -> **BE nuevo** (`.update_novac.sh` reconstruye y reinicia los contenedores y ejecuta `git reset --hard`/`git clean -fd` en el servidor: respaldar secretos locales antes) -> comprobar arranque, login, 401 sin sesion y ausencia de 503 en los logs.
- [ ] [OPERADOR] **Solo ahora publicar el FE** y actualizar **todas** las maquinas: Electron comprueba al arrancar (`autoDownload=false`, `autoInstallOnAppQuit=false`) y el operador de cada maquina debe pulsar "Actualizar"; verificar la version de cada una. [AUTO: comportamiento por lectura del codigo; NO se ejecuto un instalador ni una auto-actualizacion real, ni en Windows]
- [ ] [OPERADOR] No cambiar `usa_mora`: se conserva la configuracion de cada empresa.

**Pruebas manuales** (en una copia restaurada del respaldo antes de la release; en produccion solo lecturas y supervisar el primer cobro real). Flujo, calculos y contrato: [AUTO] suites y E2E, pero la configuracion real, la impresion nativa y los datos reales son [OPERADOR]:

- [ ] Cobro sin mora; con mora (automatica); solo mora (sin capital); mora personalizada; varias facturas en un recibo. Balance de la factura y del cliente bajan solo por el capital; el recibo imprime el balance del cliente del BE (seccion 11).
- [ ] Recibos: listado, ver, imprimir (la impresion nativa y el PDF en Windows no estan probados).
- [ ] Reportes: CxC por cliente con y sin mora, en PDF y en Excel (nombres distintos por modalidad; con mora lleva el porcentaje y la fecha de calculo).
- [ ] Anulaciones **autorizadas**: con `recibo_ingreso_revertir_recibo` anula y el cliente vuelve a su balance; sin el permiso no aparece el icono y el BE responde 403.
- [ ] Un usuario de cada rol (seccion 10).

**Compatibilidad FE/BE** (matriz medida, seccion 1): FE nuevo + BE nuevo = operativo; FE viejo + BE nuevo = no cobra (409, sin escribir); FE nuevo + BE viejo = cobra sin validar, sin CxC con mora, sin balance impreso y **no anular**; FE viejo + BE viejo = estado anterior con su defecto original. Reproducible con `scripts/compat/ejecutar.sh` (`docs/e2e.md` del FE). [AUTO]

**Rollback y CONDICIONES DE PARADA** (detalle: seccion 3 y paso 13 de la seccion 6). **Detenerse y no avanzar al paso siguiente** si ocurre cualquiera de:

1. La consulta 2 o la 3 del preflight devuelven filas, o la 5 muestra una secuencia menor al maximo emitido.
2. La migracion aborta (no se toco ningun dato; resolver fuera de este despliegue).
3. Tras el BE nuevo aparece cualquier 503 (`empresa_no_configurada`, `configuracion_mora_no_disponible`) o no responde el login / el 401 sin sesion.
4. El respaldo no se puede leer con `pg_restore --list`.
5. Una maquina muestra "Actualice la aplicacion" y no puede actualizarse: no cobrar con ella.
6. En el primer cobro real el balance de la factura o del cliente no baja exactamente por el capital, o aparece un 409 `mora_discrepancia` / `balance_cambiado` repetido.
7. Se detecta que se esta operando con `RAILS_ENV=development`.

Accion ante una parada: no editar balances ni recibos a mano; si el problema es la mora, `usa_mora=false` (los cobros sin mora siguen); volver el BE viejo solo con cobros suspendidos y **sin anular ni borrar ningun recibo**; volver solo el FE bloquea los cobros (409) pero es seguro.

## 13. Limitaciones conocidas

- Limitacion preexistente (no es regresion): con permiso de preventa y mora, la configuracion `cxc_preventa_mora` no existe en el mapa de `pdf/reportes.ts` y el PDF de ese caso queda sin configuracion (detalle en `docs/ai/09-reports-printing-export.md` del FE).
- En el PDF de CxC con mora, un encabezado muy largo omite la aclaracion para no desbordar el margen.
- La validacion del rango de fechas invertido (fecha inicial posterior a la final) existe solo en el FE; llamando a la API directamente el BE devuelve el reporte vacio.
- En el historial de pagos de **ingresos**, los pagos de la misma fecha se ordenan por id de recibo descendente (determinista); el comportamiento anterior dejaba ese empate en el orden no definido del servidor. El historial de **viajes** conserva el orden del servidor.
- Lo no probado: Firebase real, DGII real, instaladores Electron, auto-actualizacion real, Windows e impresion nativa (ver la leyenda de la seccion 12).
