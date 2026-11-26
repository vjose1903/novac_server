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

En una factura adelantada vinculada a un conduce, esta política registra la decisión futura sobre cuándo afectar existencias. Se detectó riesgo de doble descuento cuando factura adelantada y conduce vinculado actualizan existencia. `al_facturar` significa que la factura descuenta y el conduce relacionado solo documenta la entrega; `al_conducir` significa que la factura no descuenta y el conduce hace la salida física. El valor permanece nullable y sin default, y es requerido para considerar completa la configuración. No se aplica a los flujos legacy ni habilita el costeo hasta integrar y probar esos movimientos.

`metodo_costeo` se devuelve como `promedio_ponderado_movil`, pero no es editable. La moneda y la tasa de cambio se conservan por factura según la decisión del usuario; no se configura aquí.

## Contrato de respuesta

GET y PUT mantienen `{ data, msg }`. `data` contiene:

- `configuracion`: valores guardados, `singleton_key`, `revision`, `actualizado_por_id`, `updated_at` y el método fijo.
- `configuracion_completa`: indica si se escogieron las políticas requeridas y, si se capitalizan cargos, la base de prorrateo.
- `estado_calculo: "no_disponible"`.
- `diagnosticos`: decisiones pendientes y el aviso de que estas opciones aún no se aplican.
- `opciones`: valores permitidos con etiqueta y ejemplo para cada opción.
- `capacidades`: `costeo_compras_habilitado: false`, `politicas_capturadas_sin_aplicar: true` y el estado de integración de cada flujo.

`costeo_compras_habilitado` permanece `false` independientemente de qué políticas se guarden. Solo se podrá habilitar en una implementación posterior, tras integrar y validar ledger de compras, salidas de ventas, devoluciones, promedio móvil y control de stock negativo. Si se mezclan impuestos recuperables y no recuperables por factura o línea, cada importe debe clasificarse antes de habilitar costeo. Guardar una política no debe inducir a pensar que ya modifica asientos o costos.

## Escritura y concurrencia

PUT recibe `configuracion_inventario_costeo` con `expected_revision` y cero o más campos de política. Los campos omitidos conservan su valor; `null` los deja sin configurar. Una instalación sin fila crea el singleton con `expected_revision: 0`. No se aceptan IDs externos de empresa. La revisión se incrementa en cada escritura confirmada.

El servicio serializa escrituras con un advisory lock de transacción y comprueba `expected_revision` bajo lock de fila. Una revisión obsoleta responde `409`; valores fuera de allowlist y campos desconocidos responden `422`. La clave singleton fija y su índice único impiden duplicar la configuración.

## Compatibilidad

Se requiere ejecutar la migración nueva durante el despliegue y sincronizar el permiso mediante el seed. Este slice no cambia Firebase, la configuración anual, los asientos automáticos ni el cálculo de costo de compras.
