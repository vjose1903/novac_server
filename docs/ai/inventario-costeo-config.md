# Configuración de políticas de inventario y costeo

## Alcance y separación

Esta configuración es una fila singleton por instalación. El sistema tiene una base de datos por empresa; no se comparte la misma base entre empresas y no se acepta un selector o ID de empresa en headers ni en el body. No pertenece a Firebase ni a `config/configuration_schema.json`: conserva decisiones de negocio contable en PostgreSQL y requiere los permisos Rails del usuario.

La política de costeo decidida para el sistema es promedio ponderado móvil. No se presenta como selector. Las decisiones siguientes no tienen valor inicial y las debe escoger alguien que conozca la contabilidad de la empresa. Los valores se guardan como contrato futuro; **no se aplican todavía a compras, ventas, devoluciones ni movimientos**.

## Permiso y rutas

- `GET /configuracion_inventario_costeo`: requiere sesión y `configuracion_inventario_costeo_read_one`.
- `PUT /configuracion_inventario_costeo`: requiere sesión y `configuracion_inventario_costeo_update`.
- No se acepta `X-Empresa-Id` como selector para este singleton; el header se ignora y no cambia qué configuración se lee o escribe.
- El seed declara el permiso `configuracion_inventario_costeo` con `read_one` y `update`.

## Opciones persistidas

Todos los campos de política son nullable y sus valores se verifican con allowlist. No se inventa selección por defecto.

| Campo | Valores | Dependencia |
| --- | --- | --- |
| `itbis_recuperable` | `separar_credito_fiscal`, `incluir_en_costo` | El primero separa ITBIS realmente recuperable; el segundo trata el ITBIS de compra como no recuperable y lo suma al costo. Si la empresa mezcla ambos casos por factura/línea, tendrá que clasificar cada importe antes de habilitar costeo. |
| `cargos_indirectos` | `capitalizar_prorrateados`, `registrar_como_gasto` | Si capitaliza, necesita `base_prorrateo` |
| `base_prorrateo` | `valor_compra`, `cantidad_base`, `asignacion_manual` | Se usa cuando los cargos se capitalizan |
| `devoluciones_compra` | `revertir_costo_origen`, `promedio_vigente` | Ninguna |
| `compras_retroactivas` | `bloquear_si_hay_movimientos_posteriores`, `reprocesar_ledger`, `ajuste_periodo_abierto` | Ninguna |
| `inventario_negativo` | `bloquear`, `permitir_con_ultimo_costo`, `permitir_costo_provisional_cero` | Ninguna |
| `evento_salida_factura_adelantada` | `al_facturar`, `al_conducir` | Ninguna |

En una factura adelantada vinculada a un conduce, esta política determina cuándo afectar la existencia física y evita el doble descuento. `al_facturar` significa que la factura descuenta y el conduce relacionado solo documenta la entrega; `al_conducir` significa que la factura no descuenta y el conduce hace la salida física. El valor permanece nullable y sin default en la configuración, y es requerido para considerar completa la configuración. Una nueva factura adelantada captura una copia de la decisión; cada detalle de conduce vinculado captura también la regla que aplicó. Cambios posteriores en la configuración no alteran los documentos ya creados. Las facturas históricas se inicializan con `al_facturar` y los conduces históricos vinculados se inicializan con `al_conducir`, para preservar por separado las salidas legacy que ya registraron. El valor histórico `retirado` de las facturas adelantadas se recalcula desde las líneas de conduces activos, ya que el flujo anterior no lo reducía al anular un conduce. Esta política solo gobierna cantidades legacy: no habilita costo promedio ni un ledger valorizado.

Las cantidades despachadas vinculadas a una factura adelantada no pueden superar las unidades facturadas. Las facturas con conduces activos no se pueden editar, anular ni eliminar; primero deben anularse los conduces. Los conduces vinculados a facturas adelantadas no se editan: se anulan y se registran de nuevo para conservar las reversiones y el saldo `retirado`. Si una factura tiene historial de conduce, se puede anular conservando sus detalles relacionados; el borrado físico y la edición quedan bloqueados para preservar las claves foráneas y el historial.

`metodo_costeo` se devuelve como `promedio_ponderado_movil`, pero no es editable. La moneda y la tasa de cambio se conservan por factura según la decisión del usuario; no se configura aquí.

## Contrato de respuesta

GET y PUT mantienen `{ data, msg }`. `data` contiene:

- `configuracion`: valores guardados, `singleton_key`, `revision`, `actualizado_por_id`, `updated_at` y el método fijo.
- `configuracion_completa`: indica si se escogieron las políticas requeridas y, si se capitalizan cargos, la base de prorrateo.
- `estado_calculo: "no_disponible"`.
- `diagnosticos`: decisiones pendientes y el aviso de que las opciones de costeo aún no se aplican.
- `opciones`: valores permitidos con etiqueta y ejemplo para cada opción.
- `capacidades`: `costeo_compras_habilitado: false`, `politicas_capturadas_sin_aplicar: true` y el estado de integración de cada flujo.

`costeo_compras_habilitado` permanece `false` independientemente de qué políticas se guarden. Solo se podrá habilitar en una implementación posterior, tras integrar y validar ledger de compras, salidas de ventas, devoluciones, promedio móvil y control de stock negativo. Si se mezclan impuestos recuperables y no recuperables por factura o línea, cada importe debe clasificarse antes de habilitar costeo. Guardar una política no debe inducir a pensar que ya modifica asientos o costos.

La capacidad `movimientos_fisicos_centralizados` permanece `false`. Facturas, conduces, notas, ajustes, producciones nuevas, alta inicial de artículos y aprobación de apertura usan el servicio físico común; apertura sincroniza la diferencia entre el saldo actual y el objetivo, y las cantidades físicas admiten hasta 12 decimales. Las nuevas líneas de factura y conduce se persisten antes del movimiento y este queda ligado al encabezado y a la línea, con snapshot y reversa referenciada. Si una factura permite vender sin existencia, su movimiento registra solo la cantidad física realmente descontada; si no había existencia, conserva un evento de cantidad cero para trazabilidad e idempotencia. Los movimientos históricos existentes se marcan como legado sin inferir su documento a partir del texto del motivo. La producción conserva snapshots de ingredientes y los reversos compensan existencias. Los históricos de producción antiguos sin snapshot no pueden editarse ni borrarse, y la edición normal de artículos conserva la existencia existente. El combo actual funciona como artículo terminado con existencia propia: producción consume sus componentes y venta descuenta ese artículo. Los conduces legacy y los movimientos de notas y ajustes aún no enlazan universalmente cada movimiento con su documento y línea. Por eso no se habilita el costeo ni se declara centralizado todo el inventario.

Las rutas directas de escritura para `detalle_facturas` están deshabilitadas: las líneas de factura solo se crean, editan y anulan mediante `/cabecera_facturas`, que persiste cabecera, detalle, movimiento de inventario y receipt idempotente en una transacción. `facturas_aplicadas` conserva solo lecturas y la consulta personalizada de cantidades devueltas; las aplicaciones de facturas se escriben mediante `/notas`, junto con sus líneas y movimientos. También están deshabilitadas las rutas directas de escritura para `detalles_facturas_notas`, porque no registraban ni revertían movimientos físicos. Las líneas de devoluciones deben gestionarse mediante el flujo de notas (`/notas`), que aplica el movimiento dentro de la transacción. Los ajustes manuales de `/movimientos_inventarios` requieren `idempotency_key`; el movimiento se registra con referencia estructurada a sí mismo, y los reintentos idénticos devuelven el evento existente.

La creación `POST /notas` requiere `idempotency_key` en el body. Dentro de una sola transacción adquiere primero el lock de `Inventario::Ledger`, consulta el recibo y luego bloquea facturas y detalles de factura por ID ascendente. Repetir la misma clave y payload devuelve el resultado exitoso guardado; la misma clave con distinto payload o actor se rechaza. El backend persiste nota, aplicaciones y detalles antes de cambiar balances o existencia. Una nota de crédito repone existencias con movimientos físicos ligados polimórficamente a la nota y a cada `DetalleFacturaNota`; cada línea usa una clave estable derivada de la clave de nota y su ID. Las notas de débito no mueven existencia.

Antes de aplicar una devolución de crédito, la suma de las devoluciones activas previas más las nuevas líneas, en `cantidad_en_unidades`, no puede superar las unidades base facturadas por cada detalle. La consulta `GET /facturas_aplicadas/custom/get_cantidad_devuelto/:ids` también devuelve esta suma en unidades base; el cliente debe compararla con `DetalleFactura.cantidad_en_unidades`, no con la cantidad en la unidad de venta. El costeo sigue deshabilitado.

DGII es una llamada externa y no puede revertirse con la transacción PostgreSQL. Si hubo un intento de envío pero el registro local no se confirmó, queda un recibo de resultado incierto y el mismo `idempotency_key` no vuelve a enviar la nota; se debe verificar su estado con DGII antes de iniciar una operación nueva. La ruta de cancelación de notas sigue sin implementar y este flujo no crea reversos de notas canceladas todavía.

La creación y edición de facturas requiere `idempotency_key`; el backend guarda un recibo en la misma transacción que el documento y sus movimientos. El mismo reintento devuelve la respuesta original. Reutilizar la clave con contenido diferente responde conflicto. Este contrato evita duplicar salidas/entradas físicas, pero no aplica costo promedio ni registra asientos contables.

Actualización de notas: la creación `POST /notas` requiere `idempotency_key` en el body. Dentro de una transacción adquiere primero el lock de `Inventario::Ledger`, consulta el recibo y luego bloquea facturas y detalles de factura por ID ascendente. El mismo key y payload devuelve el resultado guardado; el mismo key con distinto payload o actor se rechaza. Nota, aplicaciones y líneas se persisten antes de modificar balances o existencia. Una nota de crédito repone existencia con movimientos físicos ligados a la nota y a cada `DetalleFacturaNota`; cada movimiento de línea usa una clave estable derivada de la clave de nota y el ID persistido. Las notas de débito no mueven existencia.

Antes de devolver, la suma de notas de crédito activas previas más las nuevas líneas, en `cantidad_en_unidades`, no puede superar las unidades base facturadas por cada detalle. Las notas de débito no consumen ese límite ni se incluyen en el GET de cantidades devueltas. El servidor deriva las unidades base de la cantidad comercial, la unidad y el factor guardado/configurado para el artículo; si el body incluye `cantidad_en_unidades`, se valida contra el cálculo y se rechaza un desajuste. No se acepta una devolución comercial positiva que se convierta a cero unidades base. `detalles_facturas_notas.cantidad_en_unidades` se guarda como `NUMERIC(30,12)`; el serializer lo conserva como número JSON. La consulta `GET /facturas_aplicadas/custom/get_cantidad_devuelto/:ids` devuelve la suma en unidades base; el consumidor debe compararla con `DetalleFactura.cantidad_en_unidades`, no con cantidad en unidad de venta. La valoración/costeo sigue deshabilitada.

DGII es una llamada externa y no puede revertirse con la transacción PostgreSQL. Antes de iniciar efectos fiscales, `/notas` confirma una reserva `pending` del key/fingerprint en una transacción propia. Un reintento del mismo key y payload ve `pending` o `uncertain` y devuelve conflicto con indicación de revisar el estado; nunca vuelve a llamar a DGII. Si el proceso cae antes de llamar al gateway, esa reserva también permanece `pending` y requiere revisión/recuperación de soporte; se privilegia no duplicar el documento externo. Una validación o fallo normal antes del gateway finaliza el recibo como `failed` tras revertir la transacción fiscal. Si DGII responde con éxito, los efectos locales y el estado `succeeded` se confirman juntos. Si DGII devuelve un rechazo definitivo, el error se guarda como `failed`; si el gateway falla con resultado ambiguo o el proceso cae después de enviarlo y antes de confirmar PostgreSQL, el estado queda `uncertain`. Estos dos últimos estados no se reenvían automáticamente.

El flujo de `/cabecera_conduces` también requiere `idempotency_key`. Guarda la cabecera y las líneas antes de aplicar sus movimientos y persiste el receipt en la misma transacción. Cada evento físico referencia el conduce y el detalle, con snapshots y fecha efectiva. Un reintento idéntico devuelve la respuesta original; usar la clave con contenido distinto devuelve conflicto. Las cantidades facturadas, despachadas y `detalle_facturas.retirado` admiten hasta 12 decimales para los despachos parciales. La API conserva campos de cantidad como números para el contrato existente con el frontend.

En una factura adelantada configurada `al_conducir`, el conduce aplica la salida física. Con `al_facturar`, actualiza `retirado` pero registra un evento documental de cantidad física cero, para evitar una segunda salida. El detalle persiste la política de salida aplicada antes de generar el movimiento, de modo que la anulación use la misma decisión histórica. Un conduce ligado a una factura normal también es documental: la salida ya se contabilizó al registrar la factura, por lo que el conduce no vuelve a descontar existencia. Se valida que la factura esté activa y que el detalle use el mismo artículo. Al anular, se crea una reversa enlazada al movimiento original y se reduce `retirado` cuando corresponde; el estado del conduce bloquea una segunda anulación. Los conduces vinculados a facturas adelantadas siguen sin poder editarse y ningún conduce anulado puede reactivarse mediante edición.

Los conduces históricos que no tengan un movimiento físico enlazado no se editan ni se anulan automáticamente: no es posible reconstruir con seguridad el delta real si el inventario fue limitado por la opción de vender sin existencia. El backend responde con un conflicto accionable y mantiene el documento activo para revisión. En conduces históricos con la política `al_facturar`, la salida física corresponde a la factura; anular el conduce resta `retirado`, pero no repone inventario desde el conduce.

## Escritura y concurrencia

PUT recibe `configuracion_inventario_costeo` con `expected_revision` y cero o más campos de política. Los campos omitidos conservan su valor; `null` los deja sin configurar. Una instalación sin fila crea el singleton con `expected_revision: 0`. No se aceptan IDs externos de empresa. La revisión se incrementa en cada escritura confirmada.

El servicio serializa escrituras con un advisory lock de transacción y comprueba `expected_revision` bajo lock de fila. Una revisión obsoleta responde `409`; valores fuera de allowlist y campos desconocidos responden `422`. La clave singleton fija y su índice único impiden duplicar la configuración.

## Compatibilidad

Se requiere ejecutar la migración nueva durante el despliegue y sincronizar el permiso mediante el seed. Este slice no cambia Firebase, la configuración anual, los asientos automáticos ni el cálculo de costo de compras.
# Anulación local de notas

El endpoint existente `POST /notas/anular_nota/:id` permite anular únicamente notas normales sin evidencia de interacción con DGII. Requiere `idempotency_key` y `motivo_anulacion`; la solicitud se registra como acción `cancel` en `inventario_idempotency_requests` dentro de la misma transacción que los cambios de inventario y balances. Repetir la misma clave y el mismo motivo devuelve el resultado almacenado sin reaplicar los efectos. Una clave diferente para una nota ya anulada responde conflicto y no modifica saldos.

La condición de anulada se identifica con `anulada_at`, no solo con `estado=false`: una nota rechazada o inactiva por otro flujo sin marca de anulación no se procesa como una cancelación completada y no genera reversos.

La anulación guarda `anulada_at`, `anulada_por_id` y `motivo_anulacion` en la nota y marca `estado=false`. Revierte una nota de crédito solo si cada línea inventariable tiene exactamente un movimiento fuente enlazado a la nota y a su detalle, con cantidad y artículo coincidentes; lo revierte usando `reversa_de`. Las notas legacy sin esa relación exacta requieren revisión manual. Notas de débito no modifican inventario.

Notas de serie o tipo electrónico, receipts de creación `pending`/`uncertain` y notas con campos de respuesta/evidencia DGII no se anulan localmente. Un receipt `succeeded` por sí solo no demuestra envío fiscal: notas normales guardadas localmente pueden anularse si no tienen evidencia DGII. El flujo no intenta un void ante DGII/ANECF. La anulación de notas débito valida antes de escribir que revertir la nota no deje negativo el balance actual del cliente ni el de ninguna factura aplicada; si pagos posteriores hacen que el saldo disponible sea insuficiente, la operación responde conflicto y revierte íntegramente. La anulación invierte el balance del cliente y de las facturas aplicadas bajo las mismas reglas de contado/viaje que aplica la creación, y vuelve a calcular `estado` y `tiene_nota` considerando solo notas activas.

Al anular una nota de crédito, la clasificación actual del artículo no determina si se revierte su movimiento. Si existe un movimiento fuente enlazado exactamente a la nota y al detalle, se compensa aunque el artículo se haya reclasificado después como servicio o transporte. Si la línea es actualmente inventariable y no conserva ese movimiento fuente, se bloquea antes de cambiar el estado de la nota; la transacción evita guardar una anulación parcial.
