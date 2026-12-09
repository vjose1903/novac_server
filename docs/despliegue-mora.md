# Despliegue, compatibilidad y rollback de la mora (documento canonico)

Este es el documento canonico del despliegue. El frontend (`docs/ai/10-backend-contracts.md`) y `docs/cobros-contrato.md` solo apuntan aqui.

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
| Cobro sin mora (5,000) | 200 | 200 | **409 `contrato_desactualizado`**, nada escrito | 200 |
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
| **FE primero** | FE nuevo + BE viejo, hasta que se despliega el BE | No hay validacion de la mora; el CxC con mora falla en las maquinas actualizadas; el recibo no imprime el balance del cliente; el BE viejo infla el cliente al anular recibos con mora | **Si**, silencioso: todo parece funcionar ("Recibo creado correctamente") |
| **BE primero** | FE viejo + BE nuevo, hasta que cada maquina se actualiza | Las maquinas sin actualizar no pueden cobrar (409 `contrato_desactualizado`, "Actualice la aplicacion"); lectura, listados, CxC y anulacion siguen funcionando | **No** (rechazo explicito, no se escribe nada) |

## 3. Rollback parcial (medido)

| Escenario | Resultado |
| --- | --- |
| **Solo el BE atras** (BE viejo con FE nuevo): cobro hecho con el BE nuevo (cliente 64,350 -> 15,000) y luego anulado con el BE viejo | Facturas restauradas, pero el **cliente queda en 64,541.03 (+191.03)**. El BE viejo no valida la mora y no sabe devolver solo el capital. **No es un rollback valido para operar**: con el BE viejo no se debe anular ningun recibo ni usar DELETE (ver riesgos adicionales). |
| **Hacia adelante**: cobro hecho con el BE viejo (con mora) y anulado con el BE nuevo | Correcto: el cliente vuelve a 64,350. Volver a desplegar el BE nuevo evita el problema en las anulaciones futuras (no corrige las ya infladas: ver "Que NO hacer"). |
| **Solo el FE atras** (FE viejo con BE nuevo) | Los cobros se rechazan (409) sin escribir; anular, listar y CxC siguen funcionando. Es un modo seguro (no se cobra), no operativo. |
| BE nuevo con `usa_mora=false` | Contingencia valida: se cobra sin mora; los cobros con mora se rechazan (409 `mora_deshabilitada`) y no se escribe. No requiere volver atras el BE ni el FE. |
| Migracion `20261208000000` (medida en BD aislada propia) | Con duplicados sembrados: aborta (rc=1, mensaje "No se creo el indice unico"), **huella de la tabla identica**, el indice sigue no unico y la version no queda aplicada. Sin duplicados: aplica (indice unico). Insertar un duplicado despues falla con `duplicate key`. `down` restaura el indice no unico con los datos intactos. |
| BE viejo: secuencia del recibo | El BE viejo busca la secuencia del recibo por `id = 17` (no por tipo). Si la fila del tipo 17 tiene otro id, el cobro responde 500. No se volvio a medir en esta fase (verificado antes, fase 18); comprobarlo con la consulta 1 de `docs/secuencias-preflight.md` antes de volver el BE. |

## 4. Orden recomendado (resuelve la contradiccion)

Los documentos anteriores decian "FE primero" (este documento, `docs/cobros-contrato.md` y `docs/ai/10-backend-contracts.md` del FE); QA sugeria "BE primero". La evidencia medida da la razon al **BE primero**:

1. Con FE primero, la ventana FE nuevo + BE viejo no bloquea nada y **parece correcta**, pero acepta moras y sobrepagos sin validar, no controla permisos, infla o descuadra balances al anular y rompe el CxC con mora: el fallo es silencioso. Con BE primero, la ventana FE viejo + BE nuevo falla de forma **explicita, sin escribir y con un mensaje que dice que hay que actualizar**.
2. El efecto del BE primero es disponibilidad (maquinas sin actualizar no cobran), no dinero; se acota actualizando las maquinas inmediatamente despues. El efecto del FE primero es dinero y no es visible.
3. La migracion es compatible con ambos BE, de modo que no impone orden.

Orden: respaldo y preflight -> **pausar cobros** -> migracion -> **BE nuevo** -> `usa_mora=false` -> **FE nuevo en todas las maquinas** -> `usa_mora=true`.

### Regla firme sobre la publicacion del FE

El FE se distribuye con `electron-updater` (`electron/auto-update.ts`, `src/app/core/services/electron/app-update-ui.service.ts`):

- `autoDownload = false` y `autoInstallOnAppQuit = false`: nada se descarga ni se instala solo.
- Se comprueba si hay version nueva en **cada arranque** de la aplicacion (`checkForUpdates('auto')` al inicializar); el feed es el de GitHub Releases del repositorio configurado en `electron/update-config.json` (`provider: github`).
- Al detectar una version nueva el FE muestra un aviso modal con "Cancelar" y "Actualizar". Solo si el operador pulsa "Actualizar" se descarga y, al terminar (`update-downloaded`), la aplicacion se cierra e instala. Puede cancelar y seguir trabajando con la version vieja.
- Por tanto, **publicar la release crea el aviso en todas las maquinas** en cuanto se abran. **REGLA FIRME: no publicar la release del FE hasta tener el BE nuevo desplegado y verificado** (pasos 8 y 9 del procedimiento). Una maquina que cancele el aviso queda con el FE viejo y recibe 409 `contrato_desactualizado` sin escribir hasta que actualice.
- Si la release ya se publico antes del BE: desplegar el BE ese mismo dia y **prohibir anular recibos y usar DELETE** hasta entonces (el BE viejo no es seguro para anular).

## 5. Configuracion de produccion que debe verificar el operador (solo lectura; no se ejecuto contra produccion)

1. **Variables del BE** (ninguna esta en `docker-compose.yml` ni en `docker-compose.prod.yml`: se definen en el entorno del contenedor del BE, por el mecanismo que use la instalacion):
   - `FIREBASE_EMPRESA_ID`: obligatoria. Sin ella, cobro y reporte responden 503 `empresa_no_configurada`. Debe ser el id del documento de la empresa en Firestore (`Empresas/<id>/general_configuration/app`); el operador lo toma de Firebase, no se inventa.
   - `FIREBASE_PROJECT_ID`: **si no se define, el BE usa por defecto `novac-pc-configuration`** (`FirebaseConfigurationService`). El operador debe fijarla explicitamente con el proyecto de produccion y comprobar que coincide con el del FE. (Analogamente `FIREBASE_STORAGE_BUCKET` para los logos.)
   - `GOOGLE_APPLICATION_CREDENTIALS` ya esta en los compose y apunta a `secrets/firebase-service-account.json` montado de solo lectura.
2. `usa_mora` en ese documento como **booleano**. Un string, entero, `null` o campo ausente produce 503 `configuracion_mora_no_disponible` (no se asume "deshabilitada"). La lectura se cachea 15 s si es valida y 4 s si falla: un cambio de `usa_mora` tarda hasta 15 s en aplicarse en el BE. **Importante**: el FE (incluido el viejo) lee `usa_mora` de la configuracion para decidir si calcula y muestra la mora; no cambiarlo mientras haya maquinas cobrando (ver paso 9).
3. **Entorno Rails de produccion**: `docker-compose.yml` (por defecto) fija `RAILS_ENV=development` y `docker-compose.prod.yml` fija `production`. En `development` `ApplicationController` **no registra `validateUserIsLogging!`** (no exige sesion). Confirmar que produccion corre con `docker-compose.prod.yml`/`RAILS_ENV=production`: una peticion sin sesion a `GET /recibos_ingresos` debe responder 401, no datos.
4. **Permisos (restriccion NUEVA)**: el BE viejo no tenia control de permisos (cobrar y anular respondian 200 a cualquier usuario autenticado, incluso sin roles; medido). El BE nuevo exige `recibo_ingreso_create` (POST), `recibo_ingreso_update` (PUT/PATCH), `recibo_ingreso_destroy` (DELETE) y `recibo_ingreso_revertir_recibo` (anular) y responde 403 sin ellos. El FE **no oculta ni deshabilita** el boton de anular segun `recibo_ingreso_revertir_recibo` (esa clave solo esta definida en `permisos.ts`; la UI no la consulta), de modo que un rol que hoy anula y no tenga el permiso vera el boton y recibira 403. No se cambia codigo del FE aqui; queda como **pendiente/recomendacion** (condicionar la UI a esos permisos). Antes del paso de activacion (paso 12) el operador debe revisar quien cobra y anula y, por **decision del dueño**, asignar los permisos a esos roles. Consulta de solo lectura (`scripts/compat/permisos.sql` del FE; probada en la BD aislada, devuelve el catalogo de los 4 permisos, los roles y los usuarios a los que les falta alguno):

```sql
BEGIN READ ONLY;
-- 0. catalogo: debe haber 4 filas (los 4 permisos existen como permiso+accion)
SELECT CONCAT(p.descripcion, '_', a.descripcion) AS permiso
FROM permisos_acciones pa JOIN permisos p ON p.id = pa.permiso_id JOIN acciones a ON a.id = pa.accion_id
WHERE CONCAT(p.descripcion, '_', a.descripcion) IN ('recibo_ingreso_create', 'recibo_ingreso_update', 'recibo_ingreso_destroy', 'recibo_ingreso_revertir_recibo')
ORDER BY 1;
-- 1. roles a los que les falta alguno
WITH req(permiso) AS (VALUES ('recibo_ingreso_create'), ('recibo_ingreso_update'), ('recibo_ingreso_destroy'), ('recibo_ingreso_revertir_recibo')),
tiene AS (SELECT rpa.role_id, CONCAT(p.descripcion, '_', a.descripcion) AS permiso
  FROM roles_permisos_acciones rpa JOIN permisos_acciones pa ON pa.id = rpa.permiso_accion_id
  JOIN acciones a ON a.id = pa.accion_id JOIN permisos p ON p.id = pa.permiso_id)
SELECT r.id AS role_id, r.nombre, ARRAY_AGG(q.permiso ORDER BY q.permiso) AS permisos_faltantes
FROM roles r CROSS JOIN req q
WHERE NOT EXISTS (SELECT 1 FROM tiene t WHERE t.role_id = r.id AND t.permiso = q.permiso)
GROUP BY r.id, r.nombre ORDER BY r.id;
-- 2. usuarios a los que (sumando sus roles) les falta alguno, incluidos los que no tienen roles
WITH req(permiso) AS (VALUES ('recibo_ingreso_create'), ('recibo_ingreso_update'), ('recibo_ingreso_destroy'), ('recibo_ingreso_revertir_recibo')),
tiene AS (SELECT ur.user_id, CONCAT(p.descripcion, '_', a.descripcion) AS permiso
  FROM users_roles ur JOIN roles_permisos_acciones rpa ON rpa.role_id = ur.role_id
  JOIN permisos_acciones pa ON pa.id = rpa.permiso_accion_id JOIN acciones a ON a.id = pa.accion_id JOIN permisos p ON p.id = pa.permiso_id)
SELECT u.id AS user_id, u.uid, ARRAY_AGG(q.permiso ORDER BY q.permiso) AS permisos_faltantes
FROM users u CROSS JOIN req q
WHERE NOT EXISTS (SELECT 1 FROM tiene t WHERE t.user_id = u.id AND t.permiso = q.permiso)
GROUP BY u.id, u.uid ORDER BY u.id;
ROLLBACK;
```

   Si el catalogo (consulta 0) no tiene las 4 filas, los permisos no estan sembrados en esa instalacion: resolverlo antes de activar (no se hace aqui). Los usuarios que solo leen no necesitan ninguno (decision de negocio: las lecturas no piden permisos).
5. Migracion `20261208000000` (indice unico de `secuencia_facturas.tipo_factura_id`): ejecutar antes `docs/secuencias-preflight.md` (solo `SELECT`). La consulta 2 debe devolver 0 filas. Si hay duplicados la migracion **aborta sin tocar datos** y el BE actual sigue funcionando; es reversible (`down` restaura el indice no unico) y su ventana es un reemplazo de indice sobre una tabla de decenas de filas (instantaneo). Ambos comportamientos (abortar con duplicados y `down`) se midieron en una BD aislada.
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
5. Verificar (sin cambiar) que `usa_mora` en Firebase es booleano; y ejecutar la consulta de permisos de la seccion 5 punto 4: asignar, por decision del dueño, los 4 permisos a los roles que cobran y anulan (o aceptar el 403 para el resto).

**Ventana de despliegue (BE primero)**

6. **Pausar los cobros** en todas las maquinas y prohibir **anular recibos y usar DELETE** desde este punto hasta el 12 (el BE viejo no es seguro para anular; con el BE nuevo si lo es, pero la prohibicion cubre la ventana de transicion). No cambiar `usa_mora` antes de este punto: el FE viejo lo lee y dejaria de calcular mora mientras el BE viejo aun acepta cobros.
7. Aplicar `rails db:migrate` (migracion `20261208000000`). Si aborta por duplicados: **detenerse**, no se toco ningun dato; el BE actual sigue operando; resolver con un procedimiento aprobado fuera de este despliegue.
8. Desplegar el BE nuevo. Comprobar arranque, login, 401 sin sesion, listados y que no hay 503 (`empresa_no_configurada`, `configuracion_mora_no_disponible`) en los logs. Verificar tambien `FIREBASE_PROJECT_ID`/`FIREBASE_EMPRESA_ID` efectivos del proceso.
9. Con los cobros aun pausados, poner `usa_mora=false` en Firebase y esperar 15 s (cache del BE). El FE de las maquinas toma la configuracion al arrancar; una maquina con FE nuevo que conserve un valor local distinto del servidor recibe 409 `configuracion_mora_cambio` sin escribir.
10. **Publicar la release del FE** (solo ahora: BE verificado) y actualizar **todas** las maquinas (aviso modal -> "Actualizar" -> instala). Comprobar la version de cada una. Una maquina que cancelo el aviso recibira 409 `contrato_desactualizado` y no escribe nada.

**Verificacion y activacion**

11. Humo de solo lectura en produccion: listados, reporte CxC con mora de un cliente existente, balances sin cambios, logs sin 503. El humo con cobros y anulacion se hizo antes en una copia restaurada del respaldo.
12. Reanudar cobros con `usa_mora=false` si se quiere un periodo de observacion, o pasar a `usa_mora=true` en Firebase y esperar 15 s. Las maquinas con FE nuevo que aun conserven `false` reciben 409 `configuracion_mora_cambio`: es seguro (no escribe); el FE adopta el valor del servidor, recarga las facturas, avisa y el usuario repite el cobro. Reiniciar la aplicacion tambien refresca la configuracion. Supervisar el primer cobro real: balance de la factura y del cliente bajan solo por el capital, la mora queda en el recibo y el recibo imprime el balance del cliente del BE; sin 503 ni 409 inesperados.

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

- Se probaron las dos revisiones reales de cada lado, con el FE real en Chrome (no en el Electron empaquetado, que se probo aparte en la fase de E2E) y el BE real en Docker. Firebase siempre emulado; no se probo el Firebase real, ni produccion, ni el instalador/auto-actualizacion del FE (el comportamiento del actualizador se documenta por lectura del codigo, no por ejecucion).
- **No medido**: facturas, conduces y producciones con FE viejo + BE nuevo; concurrencia entre versiones (cobros simultaneos con BE viejo y nuevo); el fallo del BE viejo con la secuencia 17 de otro id (documentado en la fase 18).
- El CxC del FE nuevo con el BE viejo falla sin PDF; el mensaje visible al usuario no se pudo capturar de forma estable (el error queda en consola: "El servidor no devolvio la mora del reporte").
- La mora personalizada solo existe en el FE nuevo (se envio por HTTP con el contrato nuevo, no por la UI).
- **Pendiente (decision del dueño, no se cambio codigo)**: condicionar la UI del FE a `recibo_ingreso_create` / `_revertir_recibo` / `_destroy` (hoy el boton de anular se muestra aunque el BE nuevo responda 403).
