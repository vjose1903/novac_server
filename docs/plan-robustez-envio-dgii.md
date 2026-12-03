# Plan: robustez del envío de e-CF a la DGII

## Objetivo

Evitar que una espera indefinida, un socket reutilizado o una respuesta inválida de la DGII termine en un error ambiguo para el cliente, y conservar suficiente información técnica para diagnosticar el caso sin exponer XML, certificados, tokens ni datos sensibles.

## Hallazgos que motivan el plan

- El cliente Ruby espera hasta 60 segundos al microservicio DGII (`BaseRequest::Client`).
- El cliente Axios del microservicio no define un timeout total propio (`timeout: 0` en el error observado).
- El envío a `/eCF/recepcionfc/api/recepcion/ecf` ha producido `Net::ReadTimeout` y `HPE_INVALID_CONSTANT`.
- `DGII_MANAGER.send_document_to_dgii` intenta ejecutar `with_indifferent_access` sobre cualquier excepción. Una excepción de Faraday no es un Hash y genera un segundo `NoMethodError`, ocultando la causa real.
- El resultado actual usa `secuenciaUtilizada: false` también cuando el resultado del envío es desconocido. Un timeout posterior a la transmisión no demuestra que la DGII no haya recibido el comprobante.
- El XML firmado se procesa en memoria y no queda disponible para comparar el documento enviado con la respuesta de la DGII.

## Diseño propuesto

### Decisiones de arquitectura adoptadas

1. **Microservicio:** cada solicitud usa un contexto independiente; la cola en memoria, si se conserva para limitar concurrencia, debe esperar el `Promise` completo de cada tarea. No se comparten datos mutables de una factura entre solicitudes.
2. **Rails y secuencias:** el estado por solicitud será local; la reserva del e-NCF se protegerá con bloqueo transaccional de fila y restricciones únicas en PostgreSQL. La protección aplica antes de activar varios workers.
3. **Cola durable:** usar un outbox en PostgreSQL insertado en la misma transacción que la factura. Un worker separado reclama trabajos con lease y reserva atómica. El trabajo conserva un snapshot inmutable del payload fiscal o una referencia/versionado que permita reconstruir exactamente el mismo payload.
4. **Caída de DGII e impresión:** la emisión/firma del e-CF continúa sin depender de la disponibilidad DGII. El e-CF firmado se persiste antes del POST; si la indisponibilidad de DGII queda confirmada, el sistema conserva el envío en cola y habilita automáticamente la RI de contingencia con la leyenda oficial, sin pedir un cambio manual por factura. Tras restablecerse el servicio, envía la cola cronológicamente, de forma sostenida y dentro del plazo documentado. La imposibilidad del emisor de generar/firmar e-CF es un flujo distinto y requiere el procedimiento de contingencia del contribuyente.
5. **Estados:** aprobado implementar los estados técnicos `queued`, `sending`, `sent_pending_validation`, `unknown` y `needs_review`, separados del resultado fiscal DGII (`accepted`, `accepted_conditional`, `rejected`) y del estado de secuencia (`unused`, `used`, `unknown`). Los resultados finales y el mapeo de datos existentes deben conservar el significado actual de cada factura; el contrato será fuente para migraciones, respuestas REST y UI.
6. **Operación:** ejecutar el worker como proceso/servicio separado, con límite de intentos, reintentos diferidos, recuperación de leases, métricas, cola de revisión y acciones protegidas de consulta/reintento; no depender de editar filas manualmente.

#### Rechazo fiscal y estado económico

El rechazo DGII no equivale por sí solo a anulación económica. Si una factura regular ya fue contabilizada antes del envío, conservar `CabeceraFactura.estado`, el asiento, inventario y saldo; guardar aparte `dgii_fiscal_status='rejected'` y la evidencia. El estado fiscal rechazado mantiene bloqueados los cobros al cliente y la reimpresión/e-CF según las guardas existentes. No crear una reversa ni nota de crédito automática. Una factura destino de reemplazo conserva el tratamiento especial de inactivar el destino y reactivar el origen; la nota electrónica rechazada permanece inactiva y sin efectos locales porque solo se contabiliza al aceptar DGII. Una nota legacy activa debe revertir sus efectos locales; si la reversa falla, conservar su estado económico activo, registrar rechazo fiscal y dejar el trabajo en `needs_review` con `NOTE_BALANCE_REVERSAL_FAILED`, sin declarar resuelta la compensación. Este error queda estacionado fuera del auto-claim, sin bloquear los envíos posteriores; el documento sigue bloqueado y requiere una resolución explícita. No reactivar históricos inactivos sin distinguir su causa fiscal frente a anulación por nota de crédito.

El flujo cubre facturas, notas y las variantes e-CF/RFCE atendidas por el microservicio. Cada trabajo debe conservar el emisor, ambiente, tipo de comprobante y credencial/contexto de autenticación que le corresponden; no asumir que una única identidad DGII sirve para varios emisores.

### 1. Clasificar explícitamente el resultado del envío

Implementar un contrato común entre el microservicio y Rails. La forma distingue el resultado de transporte/envío, el estado fiscal de DGII y el estado de uso de la secuencia:

- `accepted`: la DGII confirmó recepción/aceptación.
- `rejected`: la DGII respondió con rechazo o validación definitiva.
- `validation_error`: respuesta 4xx con detalle de la DGII.
- `auth_error`: token o certificado inválido/expirado.
- `transport_error`: DNS, conexión, TLS, timeout o respuesta HTTP inválida.
- `unknown`: se agotó la espera después de enviar y no puede determinarse si la DGII recibió el comprobante.

Cada respuesta debe incluir `request_id`, `e_ncf`, `track_id` si existe, un código de resultado/error estable, la recomendación de acción (`retry`, `reconcile`, `review` o ninguna) y el `sequence_status` (`unused`, `used`, `unknown`). No depender de analizar textos libres para decidir el flujo. `accepted` debe significar resultado fiscal final aceptado por DGII; recibir un `TrackId` por sí solo significa recibido/en proceso y nunca equivale a aceptación final.

Cuando la DGII devuelva un `trackId`, debe persistirse inmediatamente en la base de datos antes de iniciar el sondeo de estado, construir respuestas adicionales o ejecutar lógica no esencial. El microservicio debe devolverlo en su respuesta estructurada y Rails debe hacer un `upsert` del intento identificado por cliente/RNC y e-NCF. La escritura debe ser pequeña, transaccional y reintentable; si falla, debe conservarse el `trackId` en el contexto del error y marcar el intento como pendiente de persistencia para recuperarlo, sin reenviar el comprobante.

### 2. Definir tiempos de espera por etapa

Configurar límites separados en Axios y Faraday:

- conexión TCP: 10–15 segundos;
- negociación TLS: 15 segundos;
- envío del body: 30 segundos;
- espera de headers/respuesta DGII: 45–60 segundos;
- timeout total del request: máximo 75 segundos, incluyendo margen de serialización.

Usar `AbortController`/cancelación en Node y `open_timeout`/`timeout` en Faraday. El timeout debe devolver un error estructurado, nunca dejar una promesa pendiente ni un request abierto indefinidamente.

### 3. Evitar reintentos peligrosos de un POST

No repetir automáticamente el POST de recepción cuando el resultado sea `timeout`, `HPE_INVALID_CONSTANT` o conexión cerrada después de transmitir el body. En esos estados el comprobante pudo haber sido recibido.

El flujo seguro será:

1. generar y conservar un `request_id` y el e-NCF;
2. consultar el estado de recepción por `trackId` cuando exista;
3. si no existe `trackId`, consultar la disponibilidad del e-NCF mediante el endpoint de consulta permitido por DGII;
4. solo reenviar cuando la consulta confirme que no fue recibido y la política de reintento lo permita;
5. bloquear reintentos simultáneos para el mismo cliente, RNC y e-NCF.

Los reintentos automáticos con backoff y jitter se reservarán para fallos ocurridos antes de abrir/transmitir la solicitud, o para consultas idempotentes de estado. Implementar un límite de intentos y un circuit breaker para no saturar la DGII.

#### Validación de recepción cuando el POST es ambiguo

Cuando el envío termine en `timeout`, `HPE_INVALID_CONSTANT`, `ECONNRESET` o cualquier otro error ocurrido después de iniciar la transmisión, el sistema debe considerar el resultado como `unknown`. No debe generar otro e-CF ni reutilizar inmediatamente el mismo e-NCF.

La reconciliación debe seguir este flujo:

1. Para e-CF completos, si la respuesta contiene `trackId`, consultar `consultaresultado/api/consultas/estado?trackid={trackId}` hasta obtener un estado final. Mientras esté `En Proceso`, continuar con backoff y un límite de tiempo.
2. Para e-CF completos sin `trackId`, consultar `consultatrackids/api/trackids/consulta?rncemisor={rnc}&encf={e-NCF}` usando el token delegado del emisor. Esta consulta permite encontrar un `trackId` que la DGII haya generado aunque la respuesta del POST se haya perdido.
3. Para RFCE de Factura de Consumo tipo 32 por debajo de RD$250,000, no esperar `TrackId`: consultar `consultaestado/api/consultas/estado` con RNC emisor, e-NCF, código de seguridad y RNC comprador cuando exista. La recepción RFCE devuelve su estado de validación de forma síncrona; `ConsultaEstado e-CF` también permite consultar ese resumen cuando se perdió la respuesta.
4. Si la consulta por e-NCF devuelve uno o más TrackIds, guardar el `trackId`, `estado` y `fechaRecepcion`, y continuar la consulta por `trackId` cuando el estado sea `En Proceso`.
5. Tratar `Aceptado` y `Aceptado Condicional` como recepción confirmada; tratar `Rechazado` como recepción confirmada con error fiscal y conservar los mensajes y `secuenciaUtilizada`.
6. Si permanece `No encontrado`, repetir únicamente la consulta idempotente durante una ventana acotada. Solo después de agotar esa ventana, registrar el intento para revisión. El reenvío manual debe repetir la consulta del mecanismo correspondiente al tipo de comprobante y solo reencolar el XML firmado si la consulta oficial sigue indicando que no fue encontrado.
7. Antes de crear otro comprobante, verificar nuevamente el e-NCF y bloquear concurrencia por `(RNC emisor, e-NCF)` para evitar dos envíos simultáneos.

Para e-CF completos, la consulta por TrackId sigue siendo el mecanismo principal para obtener el resultado de recepción. Para RFCE, la consulta de estado por RNC, e-NCF y código de seguridad es el mecanismo de reconciliación; no se debe esperar un TrackId.

### 3.1. Respuesta de recepción como fuente de secuencia

No se utilizará una consulta previa a DGII como autorización para enviar. `ConsultaTrackIds` y `ConsultaEstado` solo informan lo que DGII ya tiene registrado; un resultado `No encontrado` no garantiza que el e-NCF esté libre ni evita una condición de carrera.

El POST de recepción será la fuente principal. Rails debe interpretar la propiedad `secuenciaUtilizada` de la respuesta de DGII:

- `true`: la secuencia no puede reutilizarse.
- `false`: la secuencia puede reutilizarse únicamente cuando DGII haya confirmado un rechazo por una causa que permita hacerlo.
- timeout, conexión cerrada o respuesta desconocida: no asumir que está libre; pasar el envío a reconciliación.

Como protección para el ambiente de pruebas, el código DGII `75` (“combinación e-NCF y código de seguridad ya utilizada”) se normaliza como `secuenciaUtilizada: true`, aunque la respuesta defectuosa de ese ambiente lo entregue como `false`. No se analiza texto libre cuando exista un código estructurado.

### 3.2. Asignación segura dentro de paquetes de comprobantes

Rails es responsable de seleccionar el e-NCF siguiente antes de que el usuario cree la factura. El valor de `secuencia_comprobantes.secuencia` representa la próxima secuencia candidata del paquete activo.

- Rails reserva la secuencia localmente antes del POST dentro de la transacción de creación.
- Si DGII devuelve `secuenciaUtilizada: true` o código `75`, Rails avanza al siguiente número y reintenta únicamente si el número todavía está dentro del paquete o existe un paquete posterior `estado=false, usado=false` para activar.
- Si el paquete llegó a `hasta` y no existe un paquete posterior disponible, no se intenta enviar otra secuencia. La operación se rechaza y la transacción local se revierte para no dejar una factura fiscalmente inválida.
- Después de una reasignación, Rails vuelve a cargar el paquete activo. Esto cubre el cambio de paquete en el límite y evita que el incremento final se pierda por atributos virtuales de ActiveRecord.
- Una respuesta `unknown` no libera ni reutiliza el e-NCF ni dispara un POST ciego; queda pendiente de reconciliación.

La comprobación de disponibilidad del paquete y la reserva deben ejecutarse dentro de la misma transacción, con bloqueo de fila y restricción única antes de habilitar el procesamiento concurrente. No se deja esta protección para una iteración posterior. El mismo contexto local debe sustituir las variables de clase compartidas de creación y envío para facturas y notas.

### 4. Reparar el manejo de excepciones en Rails

Cambiar `send_document_to_dgii` para no llamar métodos de Hash sobre excepciones. Normalizar cualquier excepción a un Hash seguro con:

- clase (`Faraday::TimeoutError`, `Faraday::ConnectionFailed`, etc.);
- código interno;
- status HTTP si existe;
- mensaje sanitizado;
- `cause` resumida;
- `retryable` y `sequence_status`.

En `DGII_MANAGER.send`, validar el tipo de respuesta antes de acceder a `[:data]`. Si la respuesta es `unknown`, guardar el documento como pendiente de verificación y devolver un conflicto controlado, sin marcarlo automáticamente como rechazado ni liberar la secuencia como no utilizada.

### 5. Normalizar errores en el microservicio

Crear un adaptador único para Axios/DGII que convierta:

- `ECONNABORTED`, `ETIMEDOUT`, `ECONNRESET`, `ENOTFOUND`;
- `HPE_INVALID_CONSTANT`;
- respuestas HTTP 4xx/5xx;
- errores de autenticación o certificado;

en el contrato común. Mantener el `cause` solo en logs internos y enviar al API un mensaje funcional sin stack trace.

El endpoint del microservicio debe responder siempre JSON válido, incluso en errores, con status apropiado (`400`, `401/403`, `409`, `502`, `504`) y `request_id`.

#### Aislamiento de solicitudes en Node

`DgiiEcfService` es una instancia singleton y hoy guarda en `this.jsonData` datos específicos del envío. El flujo nuevo debe eliminar ese estado mutable compartido: pasar un contexto inmutable por firma, envío, respuesta, generación de QR y efectos secundarios. Si se conserva una cola local, cada tarea debe retornar/esperar su promesa completa, aplicar concurrencia y manejar errores sin dejar trabajos desprendidos. La concurrencia se valida con varias solicitudes de tipos y números distintos procesadas intercaladamente.

### 6. Cola de envíos y continuidad operativa

La creación de la factura en Rails no debe depender de que DGII esté disponible en ese instante. La factura, sus dependencias, la reserva del e-NCF y una fila de outbox deben guardarse en una única transacción PostgreSQL. Si no se puede guardar el trabajo, la transacción no deja una factura fiscal sin envío registrado. No se hace HTTP dentro de esa transacción. Tras el commit, Rails solicita al microservicio generar y firmar localmente el e-CF, sin transmitirlo a DGII, para tener el XML persistido antes de responder y poder imprimir RI de contingencia. Solo la transmisión y reconciliación quedan en el worker durable separado, que reclama trabajo con lease.

El outbox guarda un snapshot inmutable/versionado de los datos fiscales con el que el microservicio genera y firma el e-CF sin llamar a DGII. Antes de intentar el POST, el XML firmado (el mismo que se enviará) y su hash se persisten en el trabajo. Si se reinicia el proceso después de firmar o durante una caída de DGII, el worker recupera y envía ese mismo XML, no uno reconstruido con datos posiblemente cambiados. Proteger el XML firmado como dato fiscal sensible con permisos restringidos, cifrado en reposo cuando el almacenamiento lo permita y una política explícita de retención/borrado. Nunca guardar certificados, contraseñas ni tokens junto al trabajo.

Un worker de Rails tomará los registros del outbox y llamará al microservicio. La cola será durable en PostgreSQL, con reintentos diferidos, backoff exponencial y jitter. Los errores de DNS, conexión, timeout, `5xx`, `HPE_INVALID_CONSTANT` y circuit breaker abierto deben devolver el trabajo a la cola cuando el estado de transmisión permita reintentar; si la transmisión pudo ocurrir, pasa a reconciliación y no repite el POST. Los errores definitivos de XML, autenticación o validación fiscal detienen el reintento automático y quedan registrados para corrección o revisión.

La indisponibilidad se detecta por errores de transporte/servicio clasificados en el envío a DGII. La integración con el API independiente de estatus DGII queda fuera de este plan. Un fallo del firmador o de la capacidad local de generar e-CF no se clasifica como caída DGII ni habilita automáticamente la misma RI; requiere el procedimiento de contingencia del emisor.

El lease debe superar el timeout del request al microservicio y renovarse si el trabajo sigue activo. El límite total del request DGII debe ser menor que el del worker hacia el microservicio; el lease debe ser mayor que ambos, con margen y heartbeat. Los proxies que formen parte del camino deben respetar un límite mayor. La creación del API no espera esos timeouts.

Estados técnicos aprobados para el envío:

- `queued`: factura creada localmente, pendiente de envío;
- `sending`: un worker posee el trabajo mediante un lease con vencimiento;
- `sent_pending_validation`: la DGII devolvió un `trackId`, pero falta el resultado final;
- `accepted`, `accepted_conditional` o `rejected`: resultado fiscal definitivo;
- `unknown`: se perdió la respuesta y requiere reconciliación por `trackId` o RNC/e-NCF;
- `needs_review`: se agotó la política de reintentos o existe una inconsistencia que requiere intervención.

Esta lista no sustituye el estado fiscal ni decide si una secuencia se usó. Persistir por separado los tres ejes, mantener las transiciones definidas en el servicio de dominio y mapear `is_aceptada`/`estado` durante la migración sin convertir pendientes o desconocidos en aceptados/rechazados. La API y la UI consumen este mismo contrato.

El worker debe ser idempotente: antes de enviar debe comprobar si el registro ya tiene `trackId` o un resultado final. Si el microservicio devuelve un `trackId`, debe guardarlo y cambiar el estado a `sent_pending_validation` antes de liberar el trabajo. Si ocurre un timeout después de transmitir, el trabajo no debe volver a enviarse ciegamente; debe pasar a `unknown` y ejecutar la reconciliación definida anteriormente.

La disponibilidad de la DGII debe controlarse con circuit breaker. Cuando se detecte una interrupción, los nuevos documentos continúan generándose y firmándose, entran al outbox y el sistema informa al usuario que el envío está pendiente. Para las operaciones que requieren entrega, el sistema habilita automáticamente la representación impresa de contingencia con la leyenda DGII, conforme a la guía vigente; no se solicita al usuario activar un modo por cada factura. Al recuperarse el servicio, verificar disponibilidad y reanudar la cola en orden cronológico, de forma sostenida, no en ráfaga, y dentro de 72 horas desde el restablecimiento. Los trabajos se ordenan por emisor y tipo de comprobante conforme a su secuencia; un intento `unknown` bloquea el reenvío de ese e-NCF hasta reconciliarlo y la política de avance del mismo emisor debe quedar explícita.

La cola debe tener límite de intentos, prioridad, visibilidad de antigüedad, métricas de backlog y una tarea periódica que recupere leases vencidos. Ninguna factura debe pasar a `accepted` solo por haber sido encolada o por recibir un `trackId`; la aceptación final siempre debe provenir de una consulta posterior a la DGII.

### 6.1. Latencia del API y decisión de impresión

La operación de creación espera únicamente a generar/firmar el e-CF después del commit y nunca espera a DGII, al `TrackId` ni a la aceptación final. Al firmar, el microservicio calcula la URL oficial del QR y Rails guarda en una misma transacción el XML firmado, la URL, el código de seguridad, la fecha de firma y `dgii_contingency=true` antes de liberar el trabajo para transmisión. Rails responde con el identificador de la factura y esos datos ya disponibles para imprimir la RI de contingencia. El envío y la reconciliación se ejecutan en segundo plano mediante el worker. Si falla la generación/firma local, no se genera una RI de e-CF; se informa el error y se deja el trabajo visible para revisión.

La representación impresa debe depender del estado persistido. `dgii_contingency` solo se activa al persistir un XML firmado; se apaga al obtener un resultado fiscal definitivo:

- `accepted` o `accepted_conditional`: imprimir la representación normal con e-NCF, datos de validación y QR;
- envío pendiente o desconocido con `dgii_contingency=true`: imprimir la representación de contingencia con el e-NCF, el QR de validación, el código de seguridad, la fecha de firma y la leyenda correspondiente; la consulta del QR puede reflejar el estado fiscal después del plazo indicado por DGII;
- `rejected`: no imprimirla como representación fiscal válida y mostrar el motivo del rechazo.

El endpoint de creación debe responder con una instrucción de impresión explícita para que el frontend no la infiera. La selección adoptada para este plan es respuesta rápida más impresión de contingencia mientras no exista aceptación final, seguida de habilitar una representación normal al aceptar DGII. La forma de los campos de respuesta sigue el contrato de estados aprobado. Si la revisión normativa/operativa no permite emitir esa representación de contingencia en este flujo, se debe resolver esa incompatibilidad antes de implementar la cola; no se cambia silenciosamente a espera síncrona.

### 7. Manejar conexiones y keep-alive

Revisar el agente HTTPS de Axios. Configurar límites de sockets, TTL de conexiones y manejo de `ECONNRESET`; destruir y recrear el socket cuando falle la lectura. Evitar reutilizar una conexión que la DGII cerró silenciosamente. Comparar el comportamiento con keep-alive desactivado en una prueba controlada antes de elegir la configuración definitiva.

### 8. Persistencia e idempotencia

Mantener separadas la fila durable del outbox y el registro/auditoría de intentos DGII. El intento de envío debe incluir:

- cliente/RNC, e-NCF y hash del XML firmado;
- `request_id`, fecha, intento y etapa;
- estado técnico del intento, separado del resultado fiscal DGII y del estado de secuencia;
- `trackId`, código y mensaje DGII;
- fecha de última consulta.

La identidad idempotente se determina por emisor/RNC, ambiente y e-NCF; el hash detecta que no se intente reutilizar la misma identidad con otro XML. El snapshot fiscal asociado al outbox debe reconstruir la misma solicitud después de reinicios, sin guardar claves privadas, tokens ni secretos.

El `trackId` debe guardarse en cuanto llegue la respuesta de recepción, incluso si el estado inicial es `En Proceso`, antes de cualquier consulta posterior. La persistencia debe:

- usar una operación atómica que permita insertar o actualizar el intento existente;
- conservar el primer `trackId` y registrar cualquier `trackId` adicional devuelto para el mismo RNC/e-NCF;
- tener índices por `(RNC emisor, e-NCF)` y por `trackId` para resolver rápidamente la reconciliación;
- actualizar estado y fecha de consulta por separado, sin borrar el `trackId` ante un timeout posterior;
- publicar o encolar la consulta de estado después de confirmar la escritura.

Usar una restricción única en PostgreSQL para impedir dos facturas/trabajos para el mismo emisor, ambiente y e-NCF, además del bloqueo de fila al reservar secuencias. El worker reclama filas de forma atómica (por ejemplo, con `FOR UPDATE SKIP LOCKED` dentro de una transacción corta), registra lease/heartbeat y confirma los cambios de estado junto con la persistencia del resultado. Un proceso de reconciliación revisa intentos ambiguos y consulta DGII sin crear facturas duplicadas.

Las subidas a Google Drive y los envíos al receptor se modelan como efectos secundarios idempotentes, con claves de operación propias y persistencia de resultado. Reprocesar o reconciliar un trabajo no debe duplicar archivos, acuses ni notificaciones.

### 9. Observabilidad segura

Registrar logs estructurados con `request_id`, e-NCF parcialmente enmascarado, duración, etapa, endpoint y código de error. Nunca registrar:

- `Authorization: Bearer`;
- certificados, contraseñas o `SIGNATURE_PSW`;
- XML completo en logs;
- datos completos de clientes.

El XML firmado sí se conserva como payload operativo del outbox hasta su transmisión y resolución, porque debe poder recuperarse y enviarse exactamente como fue generado. Esa retención no autoriza guardarlo en logs ni en copias de diagnóstico. Aplicar permisos restringidos, cifrado en reposo cuando esté disponible, auditoría de acceso y borrado conforme a una política definida. Cualquier copia extra para soporte debe tener TTL corto y autorización separada.

Los serializers de error deben extraer campos seguros de Axios/Faraday; nunca serializar directamente el objeto completo de excepción, `request`, `config`, headers o body. Redactar Authorization y datos fiscales también en logs de Rails, Node, proxy y tareas asíncronas.

Agregar métricas y alertas para timeouts, `HPE_INVALID_CONSTANT`, respuestas 4xx/5xx, estados `unknown`, duración p95/p99 y porcentaje de reintentos.

### 10. Respuesta del API al frontend

El frontend debe distinguir entre:

- rechazo definitivo: mostrar el mensaje DGII;
- error transitorio: seguir la acción recomendada por Rails; reintentar directamente solo si se confirmó que no hubo transmisión, y reconciliar primero si DGII pudo recibir el POST;
- resultado desconocido: mostrar que se está verificando el comprobante y bloquear un nuevo envío del mismo e-NCF;
- aceptación: continuar el flujo actual.

La respuesta de creación llega después de confirmar factura y outbox en PostgreSQL, sin esperar a DGII, e incluye el identificador del trabajo y el modo de impresión (`normal`, `contingency`, `wait` o `blocked`). El frontend no muestra una factura pendiente como aceptada. Los estados y su mapeo a columnas existentes siguen las decisiones funcionales aprobadas en esta conversación.

El flujo de impresión será asíncrono:

1. La creación responde rápido después del commit local e indica que el documento está pendiente de envío/resultado.
2. El frontend puede solicitar la representación de contingencia con QR mientras no haya resultado fiscal final, siempre que la preparación del e-CF ya haya persistido la URL oficial del QR, el código de seguridad y la fecha de firma.
3. El frontend espera una notificación SSE/WebSocket o consulta `GET /facturas/:id/estado-impresion` con backoff progresivo, sin consultar directamente a DGII.
4. Ruby habilita la representación normal solo después de persistir `Aceptado` o `Aceptado Condicional` de DGII; el QR se muestra también en contingencia desde que queda firmada.
5. Ante rechazo, Ruby informa la causa funcional y no presenta la factura como aceptada.
6. Los nombres de estados/campos de este flujo siguen el contrato aprobado en la sección 6.

El endpoint que genera el PDF debe repetir la validación en Rails y rechazar la solicitud si la factura no está autorizada, aunque el frontend intente saltarse la pantalla o reutilizar una respuesta anterior. Los requests de estado deben detenerse al llegar a un estado terminal y tener límite de tiempo para no generar polling indefinido. Si se usa SSE/WebSocket, la consulta periódica debe mantenerse como mecanismo de recuperación cuando se pierda la conexión.

No mostrar al usuario stacks, respuestas completas de Axios/Faraday ni detalles de certificados.

### 11. Módulo de búsqueda y administración de envíos

El módulo de búsqueda de facturas debe mostrar el estado fiscal y el estado técnico del envío por separado. La API de listado y detalle debe incluir, como mínimo:

- `estado_factura` y `estado_envio`;
- e-NCF, `trackId` cuando exista y fecha de última consulta;
- cantidad de intentos, próximo intento y último error funcional;
- `puede_imprimir`, `tipo_impresion` y si la factura está en contingencia;
- mensajes de rechazo o motivo por el que quedó en `unknown` o `needs_review`.

La búsqueda debe poder filtrar por e-NCF, fecha, cliente, estado fiscal (`accepted`, `accepted_conditional`, `rejected`), estado de cola (`queued`, `sending`, `sent_pending_validation`, `unknown`, `needs_review`) y contingencia. El detalle debe mostrar la línea de tiempo del envío: creación, entrada a cola, intentos, `TrackId`, consultas realizadas y respuesta final de la DGII.

El backend debe exponer acciones protegidas para:

- solicitar reintento individual para un trabajo elegible después de comprobar que no tiene resultado final ni otro worker activo; `unknown` solo permite reconciliación, nunca POST directo;
- reintentar todos los registros elegibles de una búsqueda, creando trabajos idempotentes y sin duplicar los que ya estén `sending` o `sent_pending_validation`;
- consultar nuevamente el estado de un `TrackId` sin reenviar el XML;
- generar la representación normal únicamente cuando el estado lo autorice;
- generar la representación de contingencia solo cuando la política de contingencia esté activa.

El worker y sus herramientas operativas deben permitir pausar/reanudar consumo, consultar el estado de salud, antigüedad y volumen del backlog, inspeccionar trabajos agotados y reencolar después de validar idempotencia. El apagado debe dejar leases recuperables y no abandonar llamadas sin clasificar.

El botón de reintento individual debe indicar el motivo y el próximo paso. Un trabajo `unknown` solo puede iniciar reconciliación; no se ofrece un reenvío POST directo hasta que esa reconciliación pruebe una condición segura definida por política. El botón de reintentar todo debe mostrar cuántas facturas elegibles encontró, pedir confirmación y devolver un resumen de encoladas, omitidas y rechazadas. Ninguna acción del frontend debe permitir reutilizar manualmente un e-NCF ni saltarse la idempotencia del backend. Estas acciones deben verificar permisos del usuario en Rails, no confiar en que la UI las oculte.

En el frontend, los listados deben mostrar el estado técnico y fiscal por separado y actualizarse por SSE/WebSocket o polling controlado. El usuario podrá abrir el detalle mientras la factura está pendiente, pero no verla como aceptada hasta que Ruby persista el resultado definitivo.

La impresión de contingencia seguirá la documentación de la DGII: incluirá el e-NCF, el QR de validación, el código de seguridad, la fecha de firma y la leyenda de emisión en modalidad de contingencia, y quedará marcada como pendiente de regularización. La preparación debe generar y guardar la URL oficial del QR junto con el XML firmado antes de iniciar la transmisión, para que esté disponible desde que el trabajo preparado permanece en la cola. Una vez aceptada por la DGII, se conserva el QR en la representación normal. El PDF normal y el PDF de contingencia deben mantener su leyenda y estado fiscal correspondientes.

## Orden de implementación

1. Normalizar errores en el microservicio y Rails, eliminar `with_indifferent_access` sobre excepciones y establecer el contrato aprobado entre servicios.
2. Hacer el microservicio seguro por solicitud: quitar estado mutable compartido y esperar cada tarea de su cola.
3. Añadir timeouts coherentes por salto y cancelar trabajos sin dejar promesas/request abiertos. El timeout DGII debe ser menor que el de Rails→microservicio, y el lease del worker debe exceder ambos con heartbeat.
4. Aplicar contexto local en Rails y proteger la reserva de e-NCF con transacción, bloqueo de fila y restricción única.
5. Crear outbox PostgreSQL y snapshot fiscal inmutable/versionado en la misma transacción que guarda la factura; generar/firmar el e-CF sin dependencia de DGII y persistir el XML firmado antes del POST; configurar worker separado, reclamación por lease, apagado recuperable y reintentos limitados.
6. Persistir el `TrackId` inmediatamente antes de cualquier sondeo y modelar por separado resultado de transporte, estado DGII y estado de secuencia.
7. Implementar reconciliación por `TrackId` y por RNC/e-NCF; un resultado `unknown` nunca envía otro POST hasta que se demuestre que es seguro.
8. Añadir idempotencia de envío y de efectos secundarios (Drive, acuses y notificaciones), circuit breaker, FIFO/partición por emisor y reglas para trabajos ambiguos.
9. Separar la respuesta rápida de creación y la preparación de impresión; generar la RI de contingencia automáticamente cuando DGII esté indisponible y habilitar la representación normal solo cuando el resultado fiscal lo permita.
10. Revisar keep-alive sin asumir que es la causa única de `HPE_INVALID_CONSTANT`.
11. Añadir observabilidad segura, métricas/alertas del backlog y procedimientos protegidos de pausa, revisión y reencolado.
12. Implementar API y UI de búsqueda/detalle/acciones con los estados aprobados, incluyendo permisos en backend y compatibilidad de registros existentes.
13. Ejecutar la verificación de la sección siguiente después de implementar el plan y antes de producción.

## Verificación antes de producción

- Simular timeout durante conexión, durante envío y después de transmitir el body.
- Simular `ECONNRESET`, `HPE_INVALID_CONSTANT`, DNS fallido, TLS inválido y respuestas 400/401/409/500/504.
- Confirmar que cada caso devuelve JSON válido y no genera `NoMethodError`.
- Confirmar que un timeout no duplica el e-NCF ni libera incorrectamente la secuencia.
- Enviar solicitudes concurrentes de facturas y notas diferentes y confirmar que no se mezclan RNC, e-NCF, totales, tipo de comprobante, XML ni QR.
- Ejecutar dos reservas simultáneas del límite de un paquete y confirmar que bloqueo/índice único impiden asignar el mismo e-NCF.
- Confirmar que factura, snapshot y outbox se confirman juntos; si falla cualquiera, no queda una factura fiscal creada sin trabajo durable ni un trabajo huérfano.
- Reiniciar Rails y Node antes, durante y después de reclamar un lease y confirmar recuperación sin pérdida ni doble POST.
- Confirmar que el `trackId` queda almacenado aunque el sondeo posterior termine en timeout o falle.
- Confirmar que una falla temporal de persistencia deja el intento recuperable y nunca provoca un reenvío automático.
- Confirmar que una caída de la DGII permite crear facturas locales y las deja en `queued` sin perder ni reutilizar el e-NCF.
- Confirmar que la recuperación de la DGII reanuda la cola sin duplicar envíos y que un worker interrumpido libera su lease.
- Confirmar que el apagado ordenado del worker renueva o libera leases y que el circuito puede pausarse/reanudarse sin edición manual de filas.
- Confirmar que una factura aceptada y una factura en contingencia se imprimen con e-NCF y QR; la contingencia también muestra el código de seguridad, la fecha de firma y su leyenda.
- Confirmar que la creación responde después de la persistencia local sin esperar la disponibilidad de la DGII.
- Confirmar que una factura pendiente o rechazada no puede generar la representación fiscal normal aunque se invoque directamente el endpoint de PDF.
- Confirmar que el frontend deja de consultar al llegar a estados terminales y que la pérdida de SSE/WebSocket activa polling de recuperación.
- Confirmar que la búsqueda distingue estado fiscal de estado de cola y muestra `TrackId`, intentos y próximo intento.
- Confirmar que el reintento individual y masivo solo encola registros elegibles y no duplica trabajos activos.
- Confirmar que la URL del QR queda persistida al firmarse la factura en cola, antes del POST a DGII, y que la factura en contingencia se imprime con QR, código de seguridad, fecha de firma y leyenda.
- Confirmar que, después de un timeout sin `trackId`, una factura recibida por la DGII se encuentra mediante la consulta por RNC/e-NCF y no se reenvía con el mismo número.
- Confirmar que un RFCE con respuesta ambigua se consulta por `ConsultaEstado e-CF`, resuelve los estados finales y no queda en sondeo de TrackId.
- Confirmar que un e-NCF realmente no encontrado queda en revisión antes de permitir reutilizarlo o generar el siguiente número.
- Confirmar que un comprobante aceptado durante un timeout se reconcilia sin reenviarse.
- Validar que ningún token, certificado, contraseña o XML completo aparece en logs.
- Probar la recuperación de estados `unknown` después de reiniciar cualquiera de los contenedores.

## Criterios de aceptación

- Ninguna solicitud queda esperando indefinidamente.
- Todo error tiene código interno, `request_id` y estado de reintento definido.
- El API nunca transforma una excepción en un segundo `NoMethodError`.
- Un POST ambiguo nunca se reintenta ciegamente.
- Solicitudes concurrentes nunca comparten contexto fiscal ni reservan el mismo e-NCF.
- La factura y el outbox se registran atómicamente; cada trabajo sobrevive reinicios, conserva el snapshot aprobado y guarda XML firmado cifrado en la base de datos antes de transmitir.
- La secuencia y el estado fiscal quedan pendientes de verificación cuando corresponde.
- Se puede diagnosticar la solicitud con logs y hash del XML sin exponer información sensible.
- El API de estatus de servicios DGII se administra como iniciativa independiente; este flujo opera con detección por errores de envío y reconciliación DGII.
- El contrato aprobado de estados y su compatibilidad con facturas existentes se preserva durante migraciones y publicación de la UI.

### Puesta en marcha del worker

Antes de usar la cola, aplicar las migraciones Rails pendientes con `bundle exec rails db:migrate`. En los despliegues con Docker Compose, el microservicio DGII y el worker pertenecen al perfil `dgii`, por lo que deben iniciarse explícitamente con `docker compose --profile dgii up -d` (usar `-f docker-compose.prod.yml` en producción). El worker no se inicia desde el arranque normal de Compose si ese perfil no está activo.

### Prueba manual en `testecf` (sin producción)

1. Usar solo el Compose de desarrollo (`docker-compose.yml`), que configura `ENV=DEV`; ese valor selecciona el entorno de certificación/test de la librería. No usar `docker-compose.prod.yml` ni credenciales/certificado de producción.
2. Confirmar localmente que `dgii_signature_microservice/.env` contiene credenciales y certificado de certificación DGII vigentes (`RNC_EMISOR`, contraseña del certificado y datos de autenticación). No pegar esos valores en tickets, chats o logs.
3. Iniciar PostgreSQL, Rails y el microservicio de desarrollo. Aplicar las migraciones antes de iniciar el worker:

   ```sh
   docker compose up -d db-dev
   docker compose run --rm agrodemi-dev bundle exec rails db:migrate
   docker compose --profile dgii up -d agrodemi-dev dgii-microservice-dev dgii-outbox-worker-dev
   ```

4. En la interfaz, abrir **Facturación electrónica → Cola de envío DGII** y confirmar que el worker aparezca activo, el circuito cerrado y el backlog sin trabajos viejos de otras pruebas. Para consultar/operar la cola, el usuario necesita el permiso `secuencia_comprobante`.
5. Crear primero una factura electrónica de consumo de prueba con un cliente/datos autorizados por la certificación DGII y un e-NCF del paquete reservado para ese ambiente. Revisar que la respuesta guarde `dgii_send_job_id`, `dgii_send_status` y `dgii_print_mode`; el XML firmado queda en la fila cifrado y no se incluye en la respuesta.
6. Dejar el worker activo. En la cola debe avanzar de `queued` a `sending`, luego a `sent_pending_validation` si DGII entrega `TrackId`, y terminar como `accepted`, `accepted_conditional` o `rejected`. Confirmar el resultado consultando el `TrackId`, intentos, y estado fiscal; verificar que el PDF normal con QR se habilite solo tras aceptación.
7. Para probar impresión de contingencia sin simular una caída de DGII: pausar el worker desde la cola, crear otra factura de prueba, confirmar que quedó firmada con `dgii_print_mode=contingency`, que la URL del QR está persistida antes de transmitir y que el PDF lleva QR, código de seguridad, fecha de firma y leyenda de contingencia; luego reanudar y esperar el resultado de testecf. No dejar trabajos pausados al terminar.
8. Repetir con una nota electrónica solo después de que el caso de factura cierre correctamente. En caso de timeout o `unknown`, usar **Consultar resultado DGII**; no forzar otro POST ni cambiar el e-NCF a mano.
9. Al terminar, confirmar que no quedan envíos `queued`, `sending`, `unknown` o `needs_review` sin revisar. Usar exclusivamente el entorno `DEV` para cualquier reintento.

La prueba manual valida el recorrido de certificación, no sustituye las pruebas de fallos de red, concurrencia, reinicio de procesos ni despliegue. La app aún genera el PDF en el cliente; no hay un endpoint Rails de PDF que pueda imponer una autorización adicional al momento de generarlo. La integración de alertas operativas depende de configurar el sistema de monitoreo del despliegue.


## Ajustes de la revisión del 1 de diciembre de 2026

Esta sección describe las correcciones de código y sustituye las políticas anteriores
de reintento y bloqueo donde difieran. No constituye evidencia de pruebas o despliegue.

- La respuesta de recepción DGII vuelve a Rails antes de archivar en Drive. El estado
  fiscal y el trabajo se confirman juntos antes de la entrega al comprador.
- Los requests SDK comparten un deadline cancelable: 80 segundos para transmitir,
  incluyendo autenticación; 65 segundos para consultar. Cada llamada SDK tiene hasta
  30 segundos. Rails espera 100/75 segundos y el lease se renueva antes de cada etapa.
  Node ejecuta un solo POST de recepción por intento, sin reintentos internos.
- Cada reenvío tras «no encontrado» realiza una consulta nueva inmediatamente antes
  del POST. Una respuesta inesperada nunca se considera un resultado vacío.
- El máximo es 200 intentos de transmisión y 200 consultas consecutivas sin resolver.
  Las preparaciones tienen su propio límite de 8. La UI distingue envíos de eventos.
- Se conserva el orden de trabajos activos; un documento en revisión deja de bloquear
  los siguientes. El e-NCF en revisión continúa reservado y no se reutiliza.
- La pausa automática se activa tras 5 fallos dentro de 25 minutos, dura 10 minutos y
  reinicia el contador tras vencer. La reactivación manual exige permisos y confirmación.
- El archivado y los envíos alternan para evitar que uno monopolice al worker.
  Una entrega al comprador interrumpida queda desconocida y no se repite a ciegas.
- El snapshot nuevo conserva DGII_ENV, configurado explícitamente como DEV o PROD en
  Rails y worker. Al firmar se persisten emisor y ambiente SDK en fiscalContext;
  documentos anteriores firmados conservan ese contexto en qrData. Los requests
  posteriores verifican ambos contra el microservicio, y se comprueba el hash del XML.
  Un trabajo antiguo sin contexto suficiente requiere revisión; no se le asigna un
  ambiente por inferencia.
- CabeceraFactura y Nota usan contexto por hilo, limpiado al terminar, en vez de
  variables mutables compartidas entre solicitudes.
- Reintentar enviar fallidos actúa sobre toda la cola elegible y revalida cada fila.
  El contador operativo también comprende toda la cola, sin depender de la página.

Compatibilidad: actualizar Rails/API, worker, microservicio y frontend coordinadamente.
Fuera de Compose se debe definir DGII_ENV explícitamente antes de crear nuevos trabajos.
API y worker deben conservar la misma secret_key_base usada para cifrar los XML.
No se ejecutaron migraciones, pruebas, builds ni despliegues durante esta corrección.
Antes de producción sigue pendiente la matriz de fallos, concurrencia y reinicios.


### Espera inicial e impresión

La firma por sí sola ya no activa contingencia. El frontend de facturas y notas
espera hasta 90 segundos consultando el resultado fiscal. Las primeras consultas
por TrackId se realizan inmediatamente y, mientras dura esa ventana inicial, un
resultado en proceso se consulta cada 3 segundos (solo GET de resultado, no POST
de recepción). Los reenvíos conservan su intervalo de cinco minutos.

Aceptado/aceptado condicional habilita impresión normal con QR. Rechazado o
requiere revisión bloquea impresión, incluso si un flag antiguo de contingencia
estuviera activo. Agotada la espera, el frontend solicita finish_initial_wait:
el servidor revalida bajo bloqueo que sigue sin resultado, tiene XML firmado,
está pendiente y han pasado al menos 90 segundos desde la creación. Solo entonces
autoriza contingencia. Un fallo al consultar no se transforma en rechazo ni en
permiso nuevo para imprimir.

La contingencia indica resultado pendiente; no garantiza que DGII no pueda
rechazar posteriormente. El outbox sigue reconciliando y actualiza el resultado.


### Ajuste de latencia del primer resultado

La espera inicial visible tiene ahora un máximo aproximado de 15 segundos y
termina en cuanto se obtiene aceptación/rechazo. La UI consulta cada 250 ms;
el worker recoge trabajo cada 250 ms estando ocioso y consulta estados «en
proceso» cada 200 ms durante los primeros 15 segundos. Estos intervalos no
son esperas mínimas ni reintentos del POST de recepción.

Drive y la entrega al comprador se procesan en un hilo separado con conexión
propia del pool y estados durables; no bloquean nuevos envíos DGII.
finish_initial_wait se conserva solo por compatibilidad y ya no habilita
contingencia. Vencer la espera deja un documento pendiente. Solo un fallo de
comunicación identificado en el envío habilita contingencia para el XML firmado;
autenticación, configuración, rechazo y «en proceso» no la habilitan.
Esta política sustituye la espera de 90 segundos descrita anteriormente.
Los tiempos reales dependen de DGII y de los trabajos pendientes; no se ha medido
la latencia ni ejecutado pruebas de carga durante este cambio.


### XML de Drive con acceso de lectura por enlace

Por autorización expresa del usuario, la política común para todos los clientes
es compartir los XML almacenados mediante permisos Drive type=anyone, role=reader,
allowFileDiscovery=false. Cualquiera que obtenga el enlace puede leerlos, sin
cuenta Google. No se comparte el token de la cuenta de servicio.

uploadFile aplica el permiso después de crear o actualizar el archivo y no
confirma la subida como exitosa si falla el permiso. La búsqueda de un XML
existente también asegura ese permiso antes de devolver su webViewLink.
El botón abre directamente Drive; se retiró el visor temporal Rails.

Para aplicar a los XML existentes, ejecutar explícitamente en cada instalación:
node -r ts-node/register/transpile-only -r tsconfig-paths/register
src/scripts/publish-drive-xml.ts --confirm-anyone-reader

El comando recorre únicamente las carpetas fiscales configuradas (DEV y PROD),
pagina sus archivos y procesa los XML. No publica las carpetas ni otros tipos
de archivo. Las políticas de Workspace pueden impedir permisos anyone; ese
error se propaga y requiere intervención del propietario/administrador.
Los clientes necesitan actualizar el microservicio y API para adoptar la
política; no se ha desplegado automáticamente en servidores remotos.
