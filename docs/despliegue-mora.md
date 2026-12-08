# Despliegue, compatibilidad y rollback de la mora

Base comparada: FE `ccb45654c` / BE `a008f729` (antes de la mora) contra FE `d8d04dc33` / BE `9d0fa163` (actual).
`git diff a008f729 HEAD -- db` esta vacio: **no hay migraciones ni cambios de esquema**; no hay migracion de datos.

## Matriz de compatibilidad (resultados reales)

Cada celda se ejecuto contra una base aislada, con Firebase simulado, enviando por HTTP (pila Rack completa, token y permisos) el
payload que construye cada version del FE: el viejo es el de `getReciboPayload` de `ccb45654c` (sin `usa_mora`, `fecha_calculo` ni
contrato por detalle; mora 604.94 en el caso real, la que calculaba el `MoraCalculator` viejo); el nuevo es el actual. Facturas: A 1,000
(sin vencer), B 49,350 vencida con abono previo (caso 191.03), C 20,000 vencida; cliente 70,350.

| FE \ BE | BE viejo | BE nuevo |
| --- | --- | --- |
| **FE viejo** | Cobros 200. B se cobra con mora 604.94 (incorrecta, sin validar). Reporte sin `total_mora`. | Cobros **409 `contrato_desactualizado`** ("falta usa_mora. Actualice la aplicacion."). Nada se escribe: facturas, cliente, recibos, detalles, metodos de pago y secuencia 17 identicos antes/despues. Reporte 200 con `total_mora`. |
| **FE nuevo** | Cobros 200: el BE viejo **ignora** `usa_mora`, `fecha_calculo`, `modo_mora`, etc. y cobra **sin validar** (acepta la mora enviada). Reporte 200 sin `total_mora`/`total_calculado` (el FE nuevo lo reporta como error: falta la mora del servidor). | Cobros 200 (A: 700; B: 48,350 con mora 191.03; C: 19,500). Anulacion 200 restaura 1,000 / 49,350 / 20,000 / 70,350. Reporte 191.03 / 49,541.03. |

Anulacion (`GET recibos_ingresos/revertir/by_id/:id`) es identica en ambos FE; el reporte es el unico otro endpoint que cambia.

### Efecto financiero incorrecto

- **FE viejo + BE viejo (linea base)**: la mora enviada (604.94) se acepta tal cual y, al anular, el BE viejo devuelve la mora al balance del
  cliente (queda inflado por la mora; con el escenario de prueba 71,054.94 en vez de 70,350). Es el defecto original.
- **FE nuevo + BE viejo**: el cobro se acepta sin validar; al anular un recibo con mora el balance del cliente queda inflado por la mora.
- **FE viejo + BE nuevo**: sin efecto incorrecto (rechazo limpio).
- **FE nuevo + BE nuevo**: sin efecto incorrecto.

## Rollback (verificado)

| Escenario | Resultado |
| --- | --- |
| Cobrar con BE+FE nuevos y **volver solo el BE** a la version vieja, luego anular y reportar | Las facturas se restauran bien (1,000 / 49,350 / 20,000), el **balance del cliente queda en 70,641.03** (+291.03 = mora 191.03 + 100): el BE viejo devuelve la mora al cliente. Reporte sin mora. Los datos guardados son legibles, pero **no anular recibos con mora con el BE viejo**. Las cifras dependen del escenario de prueba; lo constante es que el cliente queda inflado por la mora de cada recibo anulado. |
| Cobrar con BE+FE viejos y pasar al BE nuevo, luego anular y reportar | Todo correcto: 70,350 final, reporte 191.03 / 49,541.03. |
| Volver solo el **FE** a la version vieja con el BE nuevo | Los cobros se rechazan (409 `contrato_desactualizado`) sin escribir; anulaciones y reportes siguen funcionando. Es un modo seguro (no se cobra), no un modo operativo. |
| Volver solo el BE con el FE nuevo | Se cobra sin validar y sin reporte de mora (ver matriz). No es un rollback valido para operar. |

Condicion adicional para volver el BE: el BE viejo busca la secuencia del recibo por **id = 17** (`SecuenciaFactura.find_by_id(17)` en `updateSecuencias`), no por
tipo. Si la fila de secuencia del tipo 17 tiene otro id, el cobro responde 500 (`undefined method 'secuencia' for nil`). Antes de volver el
BE, verificar con `docs/secuencias-preflight.md` que la fila del tipo 17 tiene id 17.

Recomendacion: ante un problema, corregir hacia adelante o desplegar el BE nuevo con `usa_mora=false` en Firebase; no volver el BE
si ya se anularon o van a anularse recibos con mora.

## Orden de despliegue

1. **Precondiciones** (antes de desplegar el BE nuevo):
   - `FIREBASE_EMPRESA_ID` definido en el servidor (sin el, cobro y reporte responden 503 `empresa_no_configurada`).
   - `usa_mora` en Firebase como **booleano** (`true`/`false`); cualquier otro tipo se trata como invalido.
   - Permisos por accion en los roles que operan recibos: `recibo_ingreso_create`, `_update`, `_destroy` y `_revertir_recibo`.
   - Secuencias de los tipos 15, 16 y 17 verificadas con el preflight (`docs/secuencias-preflight.md`).
2. **FE primero** (esta version es tolerante: contra un BE viejo sigue cobrando, aunque sin validacion ni reporte de mora). Los equipos
   que no se actualicen quedan bloqueados para cobrar cuando llegue el BE nuevo (409 `contrato_desactualizado`).
3. **BE despues.** Confirmar el despliegue con los equipos ya actualizados.
4. **Flag**: la mora se habilita con `usa_mora=true` en Firebase una vez verificado el paso 3.

## Verificaciones posteriores

- Un cobro sin mora y uno con mora automatica (balance de factura y cliente cambian solo por el capital).
- Anulacion del ultimo recibo (balances vuelven al valor previo).
- Reporte CxC con mora: caso de referencia 191.03 / 49,541.03.
- Sin 503 en cobro/reporte (`empresa_no_configurada`, `configuracion_mora_no_disponible`).
- Un equipo con FE viejo recibe 409 `contrato_desactualizado` y no registra nada.

## Mensajes en el FE

`contrato_desactualizado` y `empresa_no_configurada` muestran un mensaje en español (actualizar la aplicacion / avisar al administrador),
no reenvian ni recargan nada y liberan `isSubmitting`.

## Limites de esta verificacion

El FE no se ejecuto en navegador: se enviaron los payloads que construye cada version. El BE viejo se monto con `git worktree` (con el
filtro git-crypt desactivado; no se copiaron secretos). Firebase siempre simulado.
