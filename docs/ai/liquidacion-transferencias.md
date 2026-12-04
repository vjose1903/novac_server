# Liquidación contable de transferencias propias

Este slice registra liquidaciones contables explícitas para transferencias entre dos cuentas bancarias propias. La creación del registro comercial de transferencia sigue siendo independiente del posting. No se generan asientos al crear o editar una transferencia.

## Configuración

- `GET /configuracion_liquidacion_transferencias?fecha=YYYY-MM-DD` devuelve la versión efectiva, la última versión publicada, la siguiente fecha publicable, opciones explícitas de cuenta de tránsito y las condiciones de las plantillas `transferencia_salida` y `transferencia_entrada`.
- `POST /configuracion_liquidacion_transferencias` recibe `{ configuracion_liquidacion_transferencia: { vigente_desde, motivo, cuenta_contable_transito_id, politica_fecha_reversa } }`.
- Cada publicación es inmutable, versionada y exige actor, motivo, cuenta auxiliar Real activa de Activo grupo 1 y política de reversa. No hay cuenta predeterminada.
- Se puede publicar la cuenta de tránsito antes de configurar las plantillas. El backend rechaza liquidar hasta que ambas plantillas publicadas estén completas y usen esa misma cuenta de tránsito.

## Liquidaciones

- `GET /transferencias/:id/liquidaciones` devuelve el estado del tránsito, diagnósticos y snapshots por pierna. Una pierna permanece visible después de su reversa.
- `POST /transferencias/:id/liquidar_salida` y `POST /transferencias/:id/liquidar_entrada` reciben `{ liquidacion: { fecha_liquidacion, request_key } }`. Las cuentas e importes se resuelven en backend.
- Cada pierna es una transacción idempotente que bloquea la transferencia y cuentas bancarias; valida fecha, tasa, conversión a moneda funcional, período abierto, política/configuración efectiva y plantilla. La pierna usa una plantilla dinámica explícita de dos líneas balanceadas.
- Las piernas se liquidan por separado y no se infiere la otra. Al revertir una pierna se cierra el ciclo de liquidación de esa transferencia: no se permite liquidar la pierna restante después de la reversa, para evitar dejar un saldo de tránsito que ya no pueda cerrarse coherentemente.
- El banco se resuelve desde la cuenta de origen/destino persistida y su cuenta contable auxiliar/control histórica queda congelada. La cuenta de tránsito se congela por versión; la segunda pierna usa el mismo snapshot de tránsito para no dejar saldo entre cuentas distintas.
- La respuesta reporta `acciones.salida_elegible` y `acciones.entrada_elegible`; `elegible` es verdadero si queda al menos una pierna sin liquidar. La elegibilidad informada no sustituye la revalidación del POST.

## Reversas

- `POST /transferencias/:id/liquidaciones/:liquidacion_id/revertir` recibe `{ reversion: { motivo, evidencia_reverso_bancario, request_key } }`. La referencia bancaria y el motivo son obligatorios; el actor sale de la sesión.
- La fecha se calcula desde la política capturada en la liquidación: `periodo_original` usa la fecha original y falla si ese mes está cerrado; `siguiente_periodo_abierto` usa el primer día del siguiente mes abierto posterior a la liquidación. No se reabre un período automáticamente ni se permite backdate manual.
- El asiento inverso utiliza las líneas, auxiliares, controles, dimensiones, roles e importes del asiento original validado; no vuelve a resolver plantillas o cuentas vigentes.
- El evento de posting y la fila de reversa se guardan en la misma transacción. Request key/fingerprint permiten replay idéntico y rechazan la reutilización con datos distintos.
- Una transferencia con liquidaciones no permite cambiar bancos, divisa, importes o fecha. La anulación comercial queda bloqueada mientras haya una pierna sin reversa; al completar las reversas se conserva la evidencia y puede anularse el registro.

## Límites vigentes

El slice acepta solo cuentas propias activas, distintas y de la misma divisa de la transferencia, con cuentas contables Real activas de Activo grupo 1 e importe positivo íntegro. Puede ser una divisa extranjera si ambas cuentas usan esa misma divisa y la transferencia conserva su tasa. No admite bancos de terceros, cruces entre divisas, liquidaciones parciales, importes de entrada distintos, diferencias cambiarias realizadas, comisiones ni confirmación automática del movimiento bancario. `evidencia_reverso_bancario` es una referencia textual; el sistema no verifica un estado de conciliación bancaria. Las plantillas deben configurarse explícitamente y no se generan cuentas ni defaults.

Al crear una transferencia, `es_moneda_funcional_snapshot` congela si su divisa es la moneda funcional junto a la tasa/fecha operativa. No se cambia por modificaciones posteriores a `Divisa.is_principal`. Si la transferencia todavía no tiene liquidaciones y se edita explícitamente la divisa, el snapshot se actualiza en esa misma operación; después de liquidar, divisa y snapshot son inmutables. Las liquidaciones nuevas exigen el booleano congelado y la línea bancaria del asiento conserva además evidencia monetaria 1:1 ligada al detalle GL y a la línea exacta de plantilla: unidades originales, divisa/código snapshot, indicador de moneda funcional, tasa y fecha aplicadas. No se vuelve a consultar `Divisa.is_principal` al liquidar/revertir ni a buscar una tasa vigente para reconstruir la evidencia. La reversa contable exacta conserva las mismas unidades/tasa/indicador, marcada como `reversa`. Esto prepara la trazabilidad para FX, pero no cambia el límite de negocio actual: no se admiten cruces entre divisas, comisiones ni efectos cambiarios realizados.

La migración `20261204150000_add_functional_currency_snapshot_to_transfers.rb` agrega el snapshot como nullable y no hace backfill. Las transferencias preexistentes sin valor solo pueden inicializarlo mediante una actualización explícita que cambie datos financieros; una actualización sin cambios financieros no lo rellena. Cambiar la divisa de una transferencia sin liquidaciones actualiza el snapshot junto con ella. Mientras falte, la transferencia no se puede liquidar. Nunca se reemplaza un snapshot por cambios posteriores a `Divisa.is_principal`. Toda reversa requiere evidencia monetaria persistida en la línea bancaria exacta del asiento original, incluso las legacy que hoy aparezcan como moneda funcional; si falta, se bloquea sin reconstrucción desde `Divisa`, la transferencia, la tasa vigente u otro dato operativo.

La migración fuente está en `db/migrate/20261130110000_create_liquidaciones_contables_transferencias.rb`; no se ejecuta desde este cambio.
