# Auditoria de seguridad del flujo de cobros (alcance limitado)

Alcance: cobro (POST/PUT `recibos_ingresos`), anulacion (`revertir`), DELETE, reporte CxC, balance de cliente/facturas por cliente y
configuracion de mora. Pruebas: `test/integration/seguridad_cobro_test.rb`, `filtros_recibos_seguridad_test.rb`.

## Modelo de datos y multi-empresa

No existe `empresa_id` en el esquema: cada instalacion/base es de una sola empresa (`FIREBASE_EMPRESA_ID` por instalacion; la cabecera
`X-Empresa-Id` solo se compara). No hay propiedad por registro: `clientes.vendedor_id` y `user_id` de facturas/recibos son datos, no
reglas de acceso. La autorizacion es por rol/accion (`Permiso` + `Accion`), y solo el controlador de recibos la exige en el servidor.

## Hallazgos

| # | Severidad | Hallazgo | Estado |
| --- | --- | --- | --- |
| 1 | Alta | Interpolacion SQL en `RecibosIngreso.filtrarRecibos` (`GET recibos_ingresos/filtro/:arg`, cualquier usuario autenticado). | Corregido (placeholder + `sanitize_sql_like`; `%` y `_` del usuario ahora son literales) |
| 2 | Alta | Interpolacion SQL en `Reportes::Recibos::Recibos` (`order` de la solicitud) y en `DetalleRecibo.get_last_recibo_by_cabecera_factura`. | Corregido (lista blanca ASC/DESC; id entero parametrizado) |
| 3 | Alta | `GET /ruta/test?fecha=` (ruta de depuracion, solo autenticacion) interpolaba `fecha` en SQL. | Corregido y **ruta eliminada** (ver "Ruta de depuracion eliminada") |
| 4 | Media | `estado=false` en el cobro: movia balances pero el recibo quedaba fuera de reportes y no se podia anular. | Corregido (409 `cobro_invalido`) |
| 5 | Media | `tipo_factura_id` arbitrario en el recibo. | Corregido (solo 17) |
| 6 | - | Lecturas sin permiso adicional (recibos, clientes, balances, CxC): **decision de negocio confirmada**, no es un hallazgo. Se exige autenticacion; no se introducen permisos de lectura. | Con pruebas (`permisos_recibos_test.rb`) |
| 7 | Baja | `balance_cliente` del recibo lo fija el cliente (campo informativo, no afecta balances; puede guardar un valor arbitrario). | Corregido (Fase 15): lo calcula el servidor; ver `docs/cobros-contrato.md` |
| 8 | Info | Ya controlados antes: sobreescritura via `id`, `fecha_equivalente`, ids de detalle, `user_id`/`numero_recibo` ignorados, factura de otro cliente (409 sin revelar su balance), 403 por accion en create/update/destroy/revertir. | Con pruebas |
| 9 | Info | Mensajes de error de configuracion de mora son fijos (no filtran la excepcion de Firebase). `filter_parameters` no incluye montos ni ids; los parametros del cobro (montos, ids) se registran en el log de Rails, sin credenciales. | Sin cambios |
| 10 | Info | La autenticacion se omite cuando `RAILS_ENV == development` (`application_controller.rb`). | Verificar que produccion nunca corra en ese entorno |

## Precision monetaria

Se eliminaron Float/`eval` en `agregar_nota_a_cabecera_factura` y `retirar_nota_a_cabecera_factura`
(`CabeceraFactura.aplicar_monto_a_balance`), `Cliente.monto_mayor_al_balance?`, el reporte de recibos y la totalizacion de CxC:
BigDecimal exacto, half-up a 2 decimales solo al final. Las columnas siguen siendo `float` en la base (sin migracion); el JSON
sigue enviando numeros (no strings). Ver `test/services/precision_monetaria_test.rb`.

## Decision pendiente: truncado vs half-up en balances

`Cliente.nuevo_balance_cliente` (balance del cliente en cobros y notas) **trunca** a 2 decimales (`truncate(2)`), mientras que
`CabeceraFactura.aplicar_monto_a_balance` (balance de la factura al aplicar o retirar notas) redondea **half-up** a 2 decimales.
Con montos de hasta 2 decimales ambos coinciden (la suma y la resta no generan mas decimales); difieren solo si un monto o un balance
almacenado trae mas de 2 decimales (p. ej. un balance 9.985 da 9.98 en el cliente y 9.99 en la factura). No se cambio ninguno de los
dos comportamientos; unificar la regla (recomendado: half-up) es una decision de negocio pendiente. Detalle y pruebas de caracterizacion: `docs/convenciones-monetarias.md`.

## Cobertura de pruebas relacionada

- Numeracion de recibos concurrentes de **clientes distintos** (`test/services/secuencias_test.rb`): sin el `.lock` de la secuencia en
  `bloquear_para_cobro` la numeracion sale repetida ([1, 1, 1, 1]); el test de un solo cliente no lo detecta porque el lock del cliente
  serializa los cobros.
- Reporte de recibos detallado: el `round(2)` de `estructura_reporte` oculta el ruido de Float en el JSON final, por eso el test
  verifica la totalizacion del modelo (`Reportes::Recibos::Recibos.get_recibos`) antes de ese redondeo.

## Politica de acceso vigente (decision confirmada)

- **Lecturas** (recibos, clientes, balances por cliente, reporte CxC): cualquier usuario autenticado, aunque no tenga roles. Sin
  autenticacion: 401. La omision de la autenticacion existe solo cuando `RAILS_ENV == "development"` (`application_controller.rb`); en
  produccion y en cualquier otro entorno `validateUserIsLogging!` esta activo (prueba que evalua la condicion para production, test,
  staging y sin valor; no se arranco el entorno production).
- **Escrituras**: `recibo_ingreso_create` (POST), `_update` (PUT/PATCH), `_destroy` (DELETE) y `_revertir_recibo` (anulacion); cada accion exige
  su permiso y uno no sustituye a otro.
- **Mensaje del 403**: el rechazo por falta de permiso responde `{ data: null, msg: ["..."] }` (lista) con un mensaje por accion (registrar,
  modificar, eliminar, anular recibos). El interceptor del FE solo notifica `msg` en lista y, para el 403, tambien un `msg` en texto
  (compatibilidad con un BE anterior); un 401/409/500 con `msg` en texto sigue sin notificarse (comportamiento previo, no modificado).
  El icono Anular del listado solo se muestra con `recibo_ingreso_revertir_recibo` (el BE rechaza igualmente la anulacion sin el permiso).
- **Mora personalizada**: la usa quien tiene `recibo_ingreso_create`; no hay permiso adicional.
- **Despliegue**: los roles sembrados Vendedor y Chofer, el usuario semilla `adm01`, los usuarios sin rol y los roles personalizados pierden el acceso a cobrar y anular si no se les asignan los permisos; la asignacion es decision del operador. Diagnostico de solo lectura y procedimiento: `docs/despliegue-mora.md` (seccion 10); orden de despliegue: ese mismo documento (seccion 4).
- **PUT/update**: con `recibo_ingreso_update` el PUT pasa la autorizacion, pero el servidor no permite editar un recibo existente (409
  `cobro_invalido`: "anule el recibo y cree uno nuevo"). El permiso y el comportamiento son coherentes: la correccion de un recibo es
  anular y volver a cobrar. DELETE de un recibo con efecto financiero responde 409 (se debe anular).

## Ruta de depuracion eliminada

`GET /ruta/test` (`application#testFunction`) devolvia la suma de ventas de contado de una fecha (solo lectura, no modificaba datos); su
origen es un commit de 2021 ("reestecturacion de la funcion de verificar update factura") con el resto del cuerpo comentado (codigo de
pruebas de DGII). No tiene consumidores: sin referencias en el frontend (`src/`, `electron/`, scripts, e2e), documentacion, compose,
Dockerfile ni configuracion (la salud del servicio es `GET /up`, otra ruta), y solo la mencionaban las pruebas de la fase anterior. Se
elimino la ruta, `testFunction` y la accion sin ruta `testFunction_`. Prueba: `/ruta/test` responde 404.
