# Apertura contable inicial

La apertura captura y aprueba asientos manuales existentes. No crea ni modifica asientos, saldos de clientes, suplidores o inventario. Seleccione un período abierto con enero abierto y los asientos completos anteriores a su inicio, validados y con comentario iniciado por `APERTURA CONTABLE:`. Para efectivo FX se admite también `APERTURA EFECTIVO FX:` si ya existe su posición aprobada para ese período.

La captura exige que todo el GL activo anterior al corte corresponda exactamente a los asientos seleccionados y que cada asiento esté balanceado. Cada línea conserva cuenta, control, entidad, importes y evidencia. Patrimonio requiere clasificación financiera vigente explícita; inventario requiere un auxiliar individual de artículo, mapeo único y apertura WAC aprobada en la fecha de corte; efectivo FX requiere su snapshot aprobado. Los auxiliares sin evidencia, cuentas comunes de inventario y partidas previas CxC/CxP sin contrato de apertura verificable bloquean la captura. No se infieren saldos a partir del catálogo actual.

La aprobación vuelve a comprobar GL y evidencias bajo los locks de período. Si cambiaron, descarte el borrador con motivo y capture de nuevo. La aprobación protege el GL anterior al corte frente a escrituras de la aplicación. El descarte conserva las líneas; las claves de solicitud permiten reintentos idénticos.

Si no existe un ejercicio previo, primero debe habilitarse y operarse el ejercicio anterior mediante el ciclo fiscal normal para registrar y validar el asiento manual. El sistema no elige fechas, crea períodos especiales ni genera un asiento de contrapartida. Si el negocio requiere una apertura sin ejercicio previo o con saldos de CxC/CxP sin evidencia existente, hace falta definir ese contrato contable antes de habilitarlo.

## API y permisos

- `GET /aperturas_contables`: períodos y aperturas históricas.
- `GET /aperturas_contables/candidatos?periodo_id=…`: asientos candidatos y diagnósticos por línea.
- `POST /aperturas_contables`: `{ apertura_contable: { periodo_id, asiento_ids, request_key } }`.
- `POST /aperturas_contables/:id/approve`: `{ apertura_contable: { request_key } }`.
- `POST /aperturas_contables/:id/discard`: `{ apertura_contable: { request_key, motivo } }`.

El permiso `apertura_contable` separa `read_all`, `read_candidates`, `create`, `approve` y `discard`. El seed debe sincronizarse por el procedimiento habitual antes de asignar los permisos.
