# Base contable para pagos a suplidores

## Cuenta histórica de CxP en compras a crédito

Las plantillas `factura_compra` (crédito en moneda funcional) y `factura_compra_credito_extranjera` (crédito con conversión histórica) deben conservar exactamente una línea de obligación con estos atributos:

- ámbito `documento`;
- lado `credito` e importe `total`;
- selector `entidad_configurada`, entidad `suplidor`, clave `pagar`;
- no omitir la línea ni seleccionar una cuenta fija.

El backend deriva el rol semántico `cuenta_por_pagar` desde esa configuración y la línea del asiento conserva suplidor, origen, cuenta auxiliar/control y si la cuenta es común. La cuenta resuelta debe ser una auxiliar real de crédito del grupo 2 con cuenta control activa. `factura_compra_contado_efectivo` no reconoce CxP y no requiere esta línea.

No se modifica una plantilla publicada. Para una empresa con versiones antiguas sin esta línea, se debe publicar una versión nueva antes de contabilizar compras a crédito; una compra no se debe contabilizar con una cuenta de suplidor no clasificable como CxP histórica.

## Subledger inicial de CxP FX

El posting procesado de una compra extranjera a crédito crea una partida append-only en `partidas_cuentas_pagar_divisas`, dentro de la transacción que guarda factura, asiento y clave de idempotencia. El writer solo usa la divisa, código, fecha y tasa guardados en la factura y el importe funcional del crédito CxP GL; no consulta el estado actual de la divisa ni recalcula desde la tasa vigente. Rechaza snapshots incompletos o una línea de CxP que no sea el único crédito procesado y validado del suplidor por el valor funcional convertido.

El subledger también registra aplicaciones de pago y partidas compensatorias de reversa. Una aplicación reduce el saldo abierto en divisa y en valor funcional histórico; la última aplicación conserva exactamente el residual funcional, aun cuando difiera del producto por la tasa redondeada. Las partidas son append-only y las facturas con movimientos FX no se editan ni se borran físicamente. El pago no implementa un estado de cuenta EFE ni una conciliación bancaria FX.

## Política versionada para pagos FX

La versión FX puede incluir el evento opcional `pago_suplidor_fx` con fuente de tasa y cuentas de ganancia/pérdida realizada separadas. Si se configura, ambas cuentas deben ser auxiliares nominales activas y distintas. La ausencia de esta política se presenta por evento y no invalida las políticas requeridas actuales ni `configurada`. Publicar crea una nueva versión inmutable y no modifica configuraciones históricas. El writer de pago FX exige la política publicada vigente para la fecha del pago.

## Plantilla de pago FX

`ensure_drafts` incluye `pago_suplidor_fx` como borrador vacío y separado de `pago_suplidor_cheque`, sin cuentas predeterminadas. El editor exige cuatro roles semánticos: débito a la CxP histórica de cada factura (`aplicacion / valor_funcional_cxp_liberado`), crédito al banco FX del pago (`pago / valor_funcional_pagado`), ganancia realizada (crédito) y pérdida realizada (débito). Estas dos líneas de diferencia se omiten cuando su importe respectivo sea cero y resuelven las cuentas desde la política FX. El backend valida la forma y lados de esos roles y el writer ejecuta la plantilla publicada sin calcular conversiones fuera de los snapshots capturados.

## Persistencia append-only del pago y reversa CxP FX

La migración aditiva `20261206140000_create_fx_supplier_payment_ledger` prepara `aplicaciones_pago_factura_divisas` (una por detalle/factura), `tenders_pago_factura_divisas` (uno por pago) y `reversiones_pago_factura_divisas` (una reversa total por pago). `PartidaCuentaPagarDivisa` admite eventos `factura`, `pago` y `reversa`; las partidas de pago apuntan al detalle, aplicación, tender y partida inicial de factura, y las de reversa apuntan a la misma aplicación/tender y a la partida de pago original. Las FK usan `RESTRICT`; hay claves únicas de idempotencia, fuente/revisión y reversa por origen, checks condicionales por evento, montos con escala 6 y tasas con escala 10.

Los modelos comparan la aplicación con el detalle de pago y el carrying histórico, el tender con la asociación polimórfica real `MetodoDePago → PagoFactura`, sus cuentas/divisa/tasa/códigos y la partida GL procesada. Las aplicaciones derivan una clave única por pago/detalle y comparan el fingerprint de todas las líneas que comparten `request_key`; reutilizarlo con otro contenido queda rechazado. Una liquidación final conserva exactamente el residual funcional abierto, aunque difiera por redondeo del producto entre importe y carrying rate. El tender conserva snapshots del banco, cuenta/control, dimensiones y la línea GL procesada. La reversa exige cabecera completa con ambos asientos contabilizados, fecha, motivo, actor e idempotencia; compara su fecha efectiva con la del asiento inverso y valida que todas las líneas GL sean el espejo completo del asiento original. Para evitar una dependencia circular al crear el evento, el asiento GL de reversa usa `PagoFactura` como origen y la clave de evento distinta `pago_suplidor_fx_reversa`; la cabecera append-only referencia el asiento ya procesado y no es origen de ese mismo asiento. Las tablas actuales `pago_facturas` y `pago_factura_detalles` no guardan divisa ni tasa y `metodo_de_pago` es polimórfica; por eso el snapshot tender fija explícitamente los FK a pago/método y valida el tipo/id polimórfico en el modelo.

## API de pago FX a suplidor y gate

- `GET /pago_facturas/fx/estado` devuelve `{ "data": true|false, "msg": [] }`. Requiere sesión autenticada y el permiso `pagos_compras.create` cuando contabilidad está activa. El frontend consulta este estado; no mantiene una copia de la variable de entorno.
- `POST /pago_facturas/fx` crea el pago y acepta una sola transferencia bancaria, una sola divisa extranjera y una o más aplicaciones a facturas de compra a crédito del mismo suplidor/divisa. Requiere `pagos_compras.create` y un período abierto. La tasa y su fuente obedecen la política publicada; el cliente no puede elegir un carrying amount ni valor funcional.
- `POST /pago_facturas/:id/revertir_fx` realiza una reversa total y append-only con fecha, motivo y clave idempotente. Requiere `pagos_compras.revertir_pago`, período abierto y que no haya actividad CxP posterior ni notas de crédito activas/pending que entren en conflicto.

El writer, snapshots, posting GL, subledger CxP dual, idempotencia y reversa completa están implementados. El gate `NOVAC_PAGOS_SUPLIDOR_FX_HABILITADOS` queda apagado por defecto (`false`); habilitarlo requiere una decisión de despliegue después de la aceptación de QA y verificar que exista una política y plantilla publicadas. El circuito no cubre pagos mixtos, múltiples transferencias/divisas, EFE ni conciliación bancaria FX. Las migraciones del circuito deben aplicarse mediante el proceso normal antes de usar los endpoints.

## Pago local a suplidor mediante cheque

Con contabilidad activa, `POST /pago_facturas` usa `Contabilidad::PagoSuplidorConCheque`. El contrato acepta una sola modalidad y cuenta bancaria explícita:

```json
{
  "idempotency_key": "UUID por intento lógico",
  "suplidor_id": 17,
  "fecha_equivalente": "2026-12-03",
  "pago_factura_detalles": [
    { "cabecera_factura_id": 42, "deposito": 1250.00 }
  ],
  "metodos_de_pago": [
    { "forma_pago": "Cheque", "monto": 1250.00, "cuenta_bancaria_id": 4 }
  ]
}
```

La respuesta serializa el pago con `data.cheque` (`id`, `secuencia`, `cuenta_bancaria_id`, `fecha_equivalente`, `monto`, `estado_liquidacion`). Los errores de validación regresan en `msg`; el endpoint no acepta método mixto, tasa/divisa cliente, actor ni saldo de factura del payload. Se verifica permiso `pagos_compras.create`.

El servicio bloquea suplidor, facturas, banco y secuencia; exige factura de compra activa, local, a crédito, del mismo suplidor y con CxP histórica procesada. La suma del cheque debe igualar exactamente las aplicaciones y ninguna puede exceder el saldo bloqueado. Factura, aplicaciones, cheque, secuencia, asiento y evento de idempotencia se guardan dentro de la misma transacción. Repetir la misma clave y carga devuelve el mismo pago; reutilizarla con otra carga es conflicto.

La plantilla publicada `pago_suplidor_cheque` debe definir exactamente dos líneas: una aplicación que debita la CxP histórica de cada factura y una única contrapartida de crédito explícita. La contrapartida puede ser la cuenta bancaria exacta del cheque (el cheque queda `emitido`) o una auxiliar fija de pasivo del grupo 2 no vinculada a banco (queda `pendiente_liquidacion`). No se elige un modo por defecto; sin plantilla completa no se registra el pago. `ensure_drafts` incluye un borrador vacío sin cuenta predeterminada para que el contador defina y publique esa política.

`Cheques ↔ PagoFactura` queda asociado con índice único y la edición, destrucción física o anulación legacy del pago/cheque relacionado se bloquea. Para el cheque pendiente, `GET /cheques/:id/liquidacion` diagnostica elegibilidad y expone el estado derivado desde evidencia append-only; `POST /cheques/:id/liquidar` recibe `{ liquidacion: { fecha_liquidacion, request_key, evidencia_bancaria } }`. El asiento debita la misma cuenta transitoria histórica acreditada al emitir el cheque y acredita la cuenta bancaria histórica configurada en el cheque. No vuelve a tocar CxP ni cambia el pago.

`POST /cheques/:id/liquidaciones/:liquidacion_id/revertir` recibe `{ reversion: { fecha_efectiva, motivo, evidencia_reverso_bancario, request_key } }`. La fecha efectiva es explícita, no anterior a la liquidación, no futura y debe pertenecer a un período abierto. Actor, motivo, referencia bancaria, fecha y asiento inverso quedan append-only. El reverso copia las cuentas, importes, roles y dimensiones de las líneas históricas de liquidación. Una liquidación revertida no puede repetirse y el cheque no puede liquidarse otra vez. Se requiere permiso `cheque.read_one`, `cheque.liquidar` o `cheque.revertir_liquidacion`, según la acción.

La migración `20261203170000_create_liquidaciones_contables_cheques` agrega la evidencia e índices de idempotencia, pero no se aplica desde el cambio. La política global de fecha de reversos sigue pendiente de la pantalla/configuración contable unificada; hasta entonces la fecha se elige explícitamente en cada reversa. El flujo legacy sin contabilidad no puede liquidarse por estos endpoints porque carece de cuenta transitoria y asiento históricos.

La migración que agrega idempotencia, la asociación y el estado de liquidación está escrita, pero no aplicada. No se han ejecutado pruebas, builds ni migraciones en este slice.
