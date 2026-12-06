# Posición inicial de efectivo en moneda extranjera

## Alcance de este corte

El flujo registra una única posición inicial global de efectivo FX para la instalación. El período fiscal solo conserva la fecha de corte. Se captura un borrador, se valida contra líneas GL exactas y una persona autorizada lo aprueba; después es inmutable. No crea asientos ni cambia saldos del mayor.

La línea de respaldo debe ser un asiento manual activo y validado, anterior al inicio del período, con comentario iniciado exactamente por `APERTURA EFECTIVO FX:`. El auxiliar debe estar incluido como efectivo/equivalente en la versión publicada de `ConfiguracionFlujoEfectivo` vigente al inicio del período, ser real y activo, no tener historia GL anterior al asiento ni otros movimientos entre el asiento y la fecha de corte, y su débito debe coincidir con unidades por tasa redondeadas a seis decimales. Si el auxiliar está enlazado a una cuenta bancaria, la divisa debe coincidir; una cuenta de caja sin banco usa la divisa explícita capturada por contabilidad.

El cierre serializa versión EFE, período, cuenta, divisa/código, unidades, tasa/fecha/fuente y el importe funcional. Se adquieren locks de encabezado, cuentas GL y líneas GL en el mismo orden de los escritores manuales. Después de aprobar, la línea enlazada queda inmutable y el lock común por cuenta bloquea escrituras GL retroactivas anteriores a la fecha de corte.

## Contrato API

- `GET /apertura_efectivo_divisa`: si existe borrador/aprobación, devuelve la única posición global desde snapshots. Si no existe, devuelve los períodos fiscales abiertos para escoger el corte.
- `GET /apertura_efectivo_divisa?periodo_fiscal_id=:id`: cuando no hay posición global, carga período, cuentas EFE válidas y configuración vigente para iniciar captura. Si ya existe posición, devuelve esa posición global (no crea una por período nuevo).
- `GET /apertura_efectivo_divisa/candidatos?periodo_fiscal_id=:id`: devuelve líneas elegibles que cumplen el prefijo de asiento y están configuradas como efectivo/equivalente al corte. Solo muestra grupos completos: todas las líneas del mismo asiento y cuenta deben ser débitos positivos elegibles, y el payload debe incluirlas todas. Si hay un crédito o una línea no elegible en el grupo, no se ofrece una selección parcial. Una cuenta puede tener más de una divisa en el mismo asiento si cada línea se captura por separado con su divisa y conversión; no se admite repetir la misma cuenta/divisa.
- `POST /apertura_efectivo_divisa`: `{ apertura_efectivo_divisa: { periodo_fiscal_id, request_key, detalles: [{ detalle_asiento_contable_id, divisa_id, unidades, tasa_aplicada, fecha_tasa }] } }` crea el único borrador; reintento idéntico por `request_key` es idempotente.
- `PUT /apertura_efectivo_divisa/:id`: recibe `apertura_efectivo_divisa` con `detalles` completos; solo actualiza borrador y conserva `request_key`.
- `POST /apertura_efectivo_divisa/:id/approve`: `{ apertura_efectivo_divisa: { request_key } }` revalida toda la evidencia, fecha y período abierto, configuración y GL bajo locks, y aprueba idempotentemente.
- `POST /apertura_efectivo_divisa/:id/discard`: `{ apertura_efectivo_divisa: { request_key, motivo } }` permite descartar solo un borrador. Registra actor, fecha, motivo y clave de idempotencia; conserva cabecera y líneas como historial y libera las líneas GL para que un nuevo borrador pueda seleccionarlas. Una aprobación no se puede descartar ni editar.

Permiso independiente: `apertura_efectivo_divisa` con `read_one`, `read_candidates`, `create`, `update`, `approve`, `discard`.

Los descartes son registros históricos inmutables y no se devuelven como posición vigente/editable en `GET`; solo puede haber un borrador y una aprobación global. Candidatos GL no están truncados por un límite fijo. Para elegibilidad, tanto la historia anterior como los movimientos posteriores consideran solo asientos activos y validados.

## Límites de seguridad y EFE

Esta es una captura de baseline parcial, no prueba que estén registradas todas las cuentas de caja/banco ni todas las monedas posibles: el sistema no dispone de una fuente autoritativa que enumere las monedas esperadas por auxiliar. Por eso la API devuelve `cobertura_efe_habilitada: false` y un mensaje de limitación. El EFE oficial **no consume** este registro y conserva el guard FX cerrado. Tampoco hay reapertura ni flujo para reemplazar una posición aprobada; correcciones requerirán una fase posterior de ajustes trazables. La fórmula EFE FX sigue bloqueada hasta registrar y reconciliar todas las posiciones y movimientos del período, las tasas de cierre y la cobertura de todas las fuentes.

La protección cubre escrituras Rails que pasan por los callbacks/locks compartidos. No cubre SQL directo ni `update_all`; el EFE futuro deberá volver a comprobar cobertura y consistencia del baseline antes de publicar cifras.
