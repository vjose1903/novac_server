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
| 3 | Alta | `GET /ruta/test?fecha=` (ruta de depuracion, solo autenticacion) interpolaba `fecha` en SQL. | Parametrizado. **Decision pendiente: eliminar la ruta** (no deberia existir en produccion) |
| 4 | Media | `estado=false` en el cobro: movia balances pero el recibo quedaba fuera de reportes y no se podia anular. | Corregido (409 `cobro_invalido`) |
| 5 | Media | `tipo_factura_id` arbitrario en el recibo. | Corregido (solo 17) |
| 6 | Media | Lecturas sin permiso: `GET recibos_ingresos` (index/show/filtro), `GET clientes/:id`, `GET clientes/custom/get_balances/:id`, reporte CxC. Solo exigen autenticacion; un usuario sin ningun rol obtiene 200 con datos financieros de cualquier cliente. | **Pendiente (decision)**: exigir permisos de lectura en el servidor requiere confirmar que los roles actuales tienen esas acciones; el resto del sistema comparte el patron |
| 7 | Baja | `balance_cliente` del recibo lo fija el cliente (campo informativo, no afecta balances; puede guardar un valor arbitrario). | Pendiente: calcular en el servidor |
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
dos comportamientos; unificar la regla (recomendado: half-up) es una decision de negocio pendiente.

## Cobertura de pruebas relacionada

- Numeracion de recibos concurrentes de **clientes distintos** (`test/services/secuencias_test.rb`): sin el `.lock` de la secuencia en
  `bloquear_para_cobro` la numeracion sale repetida ([1, 1, 1, 1]); el test de un solo cliente no lo detecta porque el lock del cliente
  serializa los cobros.
- Reporte de recibos detallado: el `round(2)` de `estructura_reporte` oculta el ruido de Float en el JSON final, por eso el test
  verifica la totalizacion del modelo (`Reportes::Recibos::Recibos.get_recibos`) antes de ese redondeo.
