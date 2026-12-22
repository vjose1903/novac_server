# Apertura contable inicial

La apertura captura y aprueba asientos manuales existentes. La importación CSV puede crear los asientos mediante el servicio manual antes de capturarlos. Seleccione un período abierto con enero abierto y los asientos completos anteriores a su inicio, validados y con comentario iniciado por `APERTURA CONTABLE:`. Para efectivo FX se admite también `APERTURA EFECTIVO FX:` si ya existe su posición aprobada para ese período.

La captura exige que todo el GL activo anterior al corte corresponda exactamente a los asientos seleccionados y que cada asiento esté balanceado. Cada línea conserva cuenta, control, entidad, importes y evidencia. Los saldos generales requieren cuenta auxiliar real activa, control compatible y clasificación explícita vigente en esa cuenta (activo, contraactivo, pasivo o patrimonio). El snapshot conserva la clasificación. Banco funcional requiere vínculo único activo con la moneda principal y mapeo compatible cuando existe. Inventario requiere un auxiliar individual de artículo, mapeo único y apertura WAC aprobada en la fecha de corte; efectivo FX requiere su snapshot aprobado. Los auxiliares sin evidencia, cuentas comunes de inventario y partidas previas CxC/CxP sin contrato de apertura verificable bloquean la captura. No se infieren saldos a partir del catálogo actual.

La aprobación vuelve a comprobar GL y evidencias bajo los locks de período. Si cambiaron, descarte el borrador con motivo y capture de nuevo. La aprobación protege el GL anterior al corte frente a escrituras de la aplicación. El descarte conserva las líneas; las claves de solicitud permiten reintentos idénticos.

Si no existe un ejercicio previo, primero debe habilitarse y operarse el ejercicio anterior mediante el ciclo fiscal normal para registrar y validar el asiento manual. El sistema no elige fechas, crea períodos especiales ni genera un asiento de contrapartida. Si el negocio requiere una apertura sin ejercicio previo o con saldos de CxC/CxP sin evidencia existente, hace falta definir ese contrato contable antes de habilitarlo.

## API y permisos

- `GET /aperturas_contables`: períodos y aperturas históricas.
- `GET /aperturas_contables/candidatos?periodo_id=…`: asientos candidatos y diagnósticos por línea.
- `POST /aperturas_contables`: `{ apertura_contable: { periodo_id, asiento_ids, request_key } }`.
- `POST /aperturas_contables/:id/approve`: `{ apertura_contable: { request_key } }`.
- `POST /aperturas_contables/:id/discard`: `{ apertura_contable: { request_key, motivo } }`.

El permiso `apertura_contable` separa `read_all`, `read_candidates`, `create`, `approve` y `discard`. El seed debe sincronizarse por el procedimiento habitual antes de asignar los permisos.

## Importación CSV

La pantalla descarga la plantilla UTF-8. Seleccione el período de corte y la fecha anterior en un período y mes abiertos. El CSV usa coma, encabezado exacto de la plantilla, hasta 2 MB y 5000 filas. Cada fila `linea` indica `asiento`, `linea`, cuenta auxiliar, `cuenta_comun` y un solo lado (`debito` o `credito`). Agrupe cada cuenta en una línea por asiento; indique la dimensión de entidad cuando corresponda y la regla EFE manual si la cuenta la exige. Las filas `cxc`/`cxp` referencian `asiento` y `linea`, y contienen entidad, documento, fechas, divisas, tasa e importes. Cada asiento debe balancear y los documentos deben sumar exactamente su línea en moneda funcional. Los importes usan punto decimal.

`POST /aperturas_contables/importacion/previsualizar` recibe `{ importacion: { periodo_id, fecha_asiento, archivo_base64 } }` y devuelve errores por fila y SHA-256. `POST /aperturas_contables/importacion` añade `lote` y crea los asientos mediante el servicio manual y un borrador de apertura en una transacción. El lote repetido con igual archivo, fecha y período devuelve la misma apertura. Requiere permisos `apertura_contable:create` y `cabeza_asiento_contable:create`. Solo se permite importar sin historia GL previa al corte; si ya existe, use la captura de asientos existentes. La aprobación sigue siendo independiente.

El archivo original y su huella se conservan con el lote y el actor. `GET /aperturas_contables/:id/archivo` requiere `apertura_contable:read_all` y devuelve el archivo como descarga autenticada. El soporte no acredita por sí solo la validez contable; la aprobación verifica las evidencias del circuito de apertura.
