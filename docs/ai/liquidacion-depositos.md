# Liquidación contable de depósitos

El depósito comercial no crea por sí solo un asiento. El asiento se registra al confirmar su liquidación, cuando el contador configuró el origen, la contrapartida y la plantilla; además deben existir evidencia bancaria y un período abierto. La liquidación debita el auxiliar GL del banco y acredita la contrapartida explícita por el monto funcional guardado en el depósito.

## Configuración

- `GET /configuracion_liquidacion_depositos?fecha=YYYY-MM-DD` entrega la versión efectiva y la más reciente, fechas publicables, tipos/modos, cuentas auxiliares elegibles y readiness de plantillas.
- `POST /configuracion_liquidacion_depositos` recibe `{configuracion_liquidacion_deposito:{vigente_desde,motivo,politica_fecha_reversa,origenes:[{tipo_origen,habilitado,modo_contrapartida,cuenta_contable_id}]}}`. Cada versión y sus filas son inmutables; la siguiente versión debe tener fecha posterior.
- `traslado_caja` requiere modo `cuenta_fija`; la cuenta configurada debe ser una auxiliar Real activa de Activo grupo 1. `otro` requiere `seleccion_documento`; el depósito guarda una auxiliar Real explícita. Una cuenta usada por cualquier cuenta bancaria no puede ser contrapartida de depósito; las transferencias propias se registran por el flujo Transferencia.
- `cobro_vinculado` se publica deshabilitado y el backend rechaza habilitarlo. `RecibosIngreso` conserva medios de pago, pero no una relación por medio que identifique la cuenta GL de fondos ya contabilizada. No se vuelve a cargar CxC/ingreso ni se presume efectivo.
- Las plantillas `deposito_traslado_caja`, `deposito_cobro_vinculado` y `deposito_otro` se crean como borradores sin cuentas. Cada plantilla debe tener exactamente dos líneas de documento por `total`: débito a `banco_deposito` (`cuenta_bancaria`) y crédito a `cuenta_contrapartida_deposito` (`cuenta_origen`). La publicación/operación requiere una plantilla vigente válida; no se generan cuentas ni defaults.

## Operación y permisos

- El CRUD del depósito acepta `tipo_origen` y, solo para `otro`, `cuenta_contable_contrapartida_id`. Los registros históricos sin tipo permanecen editables como legado, pero no se liquidan hasta clasificarlos explícitamente. Seleccionar `cobro_vinculado` devuelve un error claro.
- `GET /depositos/:id/liquidacion` muestra diagnóstico, snapshot y acciones elegibles.
- `POST /depositos/:id/liquidar` recibe `{liquidacion:{fecha_liquidacion,request_key,evidencia_bancaria}}`. El actor proviene de sesión; las cuentas e importes se vuelven a resolver desde configuración/depósito en servidor. La request key y huella identifican un replay idéntico y rechazan colisiones.
- `POST /depositos/:id/liquidaciones/:liquidacion_id/revertir` recibe `{reversion:{motivo,evidencia_reverso_bancario,request_key}}`. La reversa postea los lados inversos de las líneas históricas y preserva cuentas, dimensiones e importes; no vuelve a resolver configuración vigente.
- Permisos: `configuracion_liquidacion_deposito.read_one/create` y `deposito.read_one`, `deposito.liquidar`, `deposito.revertir_liquidacion`. Anular un depósito pendiente sigue el flujo previo; después de liquidar se exige reversa. Los campos financieros de un depósito con liquidación son inmutables y una reversa no habilita reliquidar el mismo documento.

## Límites contables

Solo se acepta una liquidación completa, depósito activo, cuenta bancaria propia activa, cuenta bancaria GL Real activa de Activo grupo 1, importes positivos consistentes con sus snapshots y fecha no anterior al depósito ni futura. La liquidación FX requiere además el snapshot histórico de moneda funcional del depósito y la política/plantilla FX indicada abajo. Si se requiere cuenta prima, comisión, cuenta/política/plantilla/período/evidencia no disponible, la operación falla sin posting. La evidencia bancaria es una referencia textual; no equivale a conciliación.

El asiento se genera en la transacción del depósito con idempotencia del motor. No se usa saldo bancario, saldo inicial ni formas de pago como origen de contrapartida. El sistema no interpreta comentarios para asignar cuentas. El origen `otro` permite cuentas explícitas del usuario, excepto auxiliares asociadas a bancos. Una cuenta o control que participa en una liquidación todavía no revertida no se puede desactivar; las cuentas inactivas de evidencia histórica anterior a esta protección siguen bloqueando la reversa, sin relajar la validación de posting.

## Liquidación en moneda extranjera

La configuración versionada por origen puede declarar una política FX con fuente explícita (`snapshot_deposito`, `tasa_cambio_por_fecha` o `captura_manual`), tratamiento del valor de origen (`conservar_valor_libros` o `reexpresar_a_tasa_liquidacion`) y dos cuentas nominales distintas de ganancia/pérdida realizada. No hay cuentas por defecto. El origen doméstico conserva su plantilla de dos líneas. FX usa plantillas separadas `deposito_fx_traslado_caja` y `deposito_fx_otro`, ambas con débito del banco por el valor a tasa de liquidación, crédito del origen por su valor según política y líneas omitibles de diferencia para ambos signos.

Cada liquidación FX guarda tasa, fuente, fecha, carrying, diferencia, versión de política, cuentas, asiento y evidencia monetaria enlazada a los roles de banco y contrapartida. La reversa copia la evidencia monetaria histórica exacta por línea; no recalcula tasa ni carrying. `cobro_vinculado` continúa bloqueado hasta disponer de vínculo verificable con recibo procesado y cuenta/snapshot histórico de fondos.

La migración agrega snapshots nullable de moneda funcional y código de divisa al depósito sin backfill. Si faltan, la revisión contable puede registrar una atestación separada en `atestaciones_monetarias_depositos`; nunca actualiza el depósito. La API exige que moneda funcional, divisa/código, importe/tasa originales coincidan con los campos persistidos, más fuente, referencia de evidencia y motivo. La atestación conserva actor, fecha, versión y clave idempotente, y no se puede modificar ni borrar. La liquidación consume sus valores congelados sin consultar `Divisa.is_principal` ni el código actual. Sin evidencia suficiente, el registro requiere revisión manual y permanece bloqueado. Una edición normal no rellena snapshots.

`POST /depositos/:id/atestacion_monetaria` requiere `configuracion_liquidacion_deposito.create`; el usuario autorizado declara que revisó la evidencia y asume la captura de la identidad monetaria histórica. Solo aplica a depósitos activos sin liquidación ni reversa y sin snapshot previo. La divisa funcional, el código y las cuentas no se infieren del catálogo ni de la configuración actual: el id de divisa debe coincidir con el registro original, y el código, la moneda funcional y su relación se declaran desde la evidencia. No hay backfill ni clasificación automática. El formulario de revisión aparece únicamente cuando el endpoint de readiness indica que falta evidencia.

## QA estático requerido

Verificar permisos 401/403; publicación versionada y sin mutación de snapshots; rechazo de `cobro_vinculado`; compatibilidad de cuenta fija de caja; bloqueo de no-cuenta auxiliar, cuenta inactiva, plantilla incorrecta, cuenta bancaria como contraparte, FX, monto/tasa inconsistente y período cerrado; liquidación con asiento balanceado por los snapshots correctos; replay idéntico y colisión de key; bloqueo de editar/anular con liquidación; reversa exacta e idempotente; imposibilidad de reliquidar después de reversar. La migración fuente no se aplica en este slice.
