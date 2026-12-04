# Reportes contables oficiales

## Libro Mayor

`GET /reportes_contables/libro_mayor` consulta líneas de asientos con `estado = true` e `is_validated = true`. Solo lee el auxiliar asociado a cada línea; no suma la cuenta de control, lo que evita duplicar saldos. Conserva asientos de reversa validados como movimientos históricos normales del mayor. Una cuenta auxiliar o control inactiva se incluye si tiene historia y su estado se devuelve como metadato.

Filtros admitidos: `periodo_fiscal_id`, o `desde` y `hasta` en ISO `YYYY-MM-DD`; opcionales `cuenta_contable_id`, `entidad_type` + `entidad_id`, `page` y `per_page`. Al pasar un auxiliar se filtra esa cuenta; al pasar un control se recorren recursivamente todos sus descendientes y se incluyen solo auxiliares, incluso cuando hay controles intermedios. El rango indicado junto con un período fiscal debe quedar dentro de sus fechas. Las cuentas se filtran por la atribución `entidad` de las líneas del asiento.

La paginación y el límite de filas se aplican en SQL. El saldo de cada línea es acumulado por auxiliar y respeta el orden fecha, asiento y detalle. Los débitos, créditos, saldo inicial y saldo final se suman en PostgreSQL con columnas numéricas y se serializan con seis decimales, sin conversiones a `float`.

## Balanza de comprobación

`GET /reportes_contables/balanza_comprobacion` usa los mismos filtros, permisos y criterio de asientos validados. Presenta por auxiliar los saldos deudor/acreedor iniciales antes de `desde`, movimientos entre las fechas y saldos deudor/acreedor al cierre de `hasta`. El universo incluye auxiliares con saldo inicial neto distinto de cero o con cualquier movimiento en el rango; excluye cuentas cuya historia anterior se netea a cero y no tuvo actividad en el rango. Así conserva cuentas con saldo inicial aunque estén inactivas o no se hayan movido durante el período, sin llenar el informe con auxiliares históricos sin saldo ni actividad. La consulta agrega y pagina en el servidor; los totales globales se calculan sobre todas las líneas filtradas y no sobre la página visible.

## Asientos pendientes y fallidos

Todos los reportes devuelven un bloque `asientos_pendientes_fallidos` con conteos separados de `pendiente`, `procesando` y `fallida`. Estas contabilizaciones no participan en importes ni saldos porque todavía no tienen líneas validadas. Su conteo se restringe por fecha, no por cuenta o entidad: antes de postear no hay líneas contables confiables para atribuirlas a esos filtros.

## Estado de Resultados

`GET /reportes_contables/estado_resultados` usa los mismos filtros de período/rango y solo suma auxiliares nominales (`tipo = N`) con asiento validado. Resuelve la categoría vigente para la fecha de cada asiento, primero en la cuenta y después en sus controles; por eso un cambio histórico de clasificación no reescribe la presentación de otros períodos. Las líneas validadas de reversa son actividad normal y compensan el asiento origen.

Los asientos identificados como `cierre_nominal` y `reverso_nominal` se excluyen: trasladan o revierten el saldo de cierre y no representan ingresos o gastos de la operación. La exclusión también aplica si el reverso se registra en un período posterior. Permanecen en el Libro Mayor y la Balanza.

El informe no suma cuentas de control. Presenta débitos, créditos e impacto por auxiliar y categoría. `ingreso`, `otros_ingresos` y `contracosto` usan crédito menos débito; las demás categorías usan débito menos crédito. Resultado neto = ingresos − contraingresos − costos + contracostos − gastos − gastos financieros + otros ingresos − otros gastos. Los importes categoría y resultado se calculan sobre todo el rango antes de paginar.

Se rechaza el reporte si hay asientos nominales validados sin `fecha_equivalente`, si una línea incluida no tiene una categoría efectiva en su fecha o si la categoría contradice el origen natural D/C de la cuenta. No se infiere categoría y no se emite un estado parcial. Las categorías históricas requieren el permiso explícito de reinterpretación para backdating; la auditoría queda junto a la clasificación.

## Permisos y solo lectura

Los endpoints usan el permiso independiente `reportes_contables`, con acciones `read_libro_mayor`, `read_balanza_comprobacion`, `read_estado_resultados` y `read_balance_general`. No reutilizan los permisos CRUD de `cabeza_asiento_contable`. El controlador solo responde `GET`; el servicio no crea asientos, líneas, cuentas ni configuraciones y no cambia estados. El seed solo declara los permisos/acciones para que el sistema pueda sincronizarlos con roles.

## Clasificación financiera

La clasificación explícita y su auditoría están documentadas en [clasificacion-financiera-cuentas.md](clasificacion-financiera-cuentas.md). El Estado de Resultados usa esa clasificación por fecha de asiento y el Balance General por fecha de corte.

## Balance General

`GET /reportes_contables/balance_general` acepta `fecha_corte=YYYY-MM-DD` o `periodo_fiscal_id`; cuando se envía solo el período, usa su fecha de cierre. Si se envían ambos, la fecha de corte debe estar dentro del período. También acepta `page` y `per_page`. No admite filtros por cuenta o entidad: el estado y su ecuación corresponden al universo completo de cuentas.

La consulta se ejecuta como lectura consistente repeatable-read y agrega auxiliares reales (`tipo=R`, `is_control=false`) con asientos activos validados hasta el fin de la fecha de corte. No filtra cuentas inactivas y no consulta saldos operativos, inventario ni balances de clientes. Las cuentas reales con saldo cero pueden omitirse. Clasifica cada auxiliar con la dimensión Balance vigente al corte, heredando desde la cuenta control más cercana; no clasifica movimiento por movimiento. Falta de clasificación para una cuenta real con saldo distinto de cero, incompatibilidad entre categoría y origen D/C, ciclo jerárquico o cualquier asiento real/nominal validado sin fecha bloquea el informe completo.

`activo` y `contraactivo` se presentan con saldo firmado débito menos crédito; `pasivo` y `patrimonio` con crédito menos débito. El renglón sintético `Resultado acumulado no cerrado` es créditos menos débitos de todas las cuentas nominales a la fecha de corte. Incluye los asientos validados de cierre nominal y reverso nominal: un cierre correcto deja nominales en cero y el resultado permanece en la cuenta real de patrimonio; un reverso posterior vuelve a abrir nominales y revierte patrimonio conforme a su fecha efectiva. No se excluyen estas operaciones ni se crea un ajuste automático.

Totales: `activos_netos = activos + contraactivos`; `diferencia = activos_netos - pasivos - patrimonio - resultado_no_cerrado`. Se compara a la precisión financiera reportada de seis decimales. Si no es cero, responde 422 con diagnóstico y no devuelve cifras parciales ni usa cuenta plug. Las filas pueden paginarse, pero subtotales, ecuación y metadatos se calculan sobre el conjunto completo antes de paginar. Los asientos pendientes/fallidos se reportan aparte por fecha de corte.

La ruta usa el permiso independiente `reportes_contables.read_balance_general`, protegido en backend y frontend. Es solo lectura; no modifica cuentas, clasificaciones, asientos ni períodos.

## Diagnóstico de preparación del Estado de Flujo de Efectivo

`GET /reportes_contables/estado_flujo_efectivo/diagnostico?desde=YYYY-MM-DD&hasta=YYYY-MM-DD` acepta el rango explícito o `periodo_fiscal_id`, con los mismos límites de período de los demás reportes: si se combinan, el rango debe quedar dentro del período. Es un diagnóstico read-only, no el Estado de Flujo de Efectivo oficial, no determina clasificación automáticamente y no crea ni cambia asientos.

La población proviene únicamente de la versión publicada de `ConfiguracionFlujoEfectivo` vigente al inicio del rango y sus auxiliares reales configurados como `efectivo` o `equivalente`. Para cada auxiliar devuelve saldos GL firmados como débito menos crédito: `saldo_inicial` acumula actividad validada anterior a `desde`, `movimiento_neto` es el neto del intervalo, y `saldo_final = saldo_inicial + movimiento_neto`. También incluye débitos/créditos del intervalo, última fecha, estado activo, clasificación explícita, indicador `restringida` y `tuvo_movimiento`. Las cifras se serializan como strings decimales a seis posiciones. Una cuenta sin actividad válida recibe importes cero y una advertencia.

Las cuentas GL enlazadas a `CuentaBancaria` que no figuren en la configuración aparecen en `cuentas_bancarias_no_incluidas` como referencia excluida; no se agregan al cálculo. Tampoco se leen `balance_inicial_libro`, `balance_inicial_banco` ni saldos operativos. Las cuentas marcadas como restringidas o inactivas se conservan como metadatos y generan advertencias; el slice no decide su presentación definitiva.

La respuesta identifica el alcance, `estado_preparacion`, `preparado_para_estado_oficial: false`, `cifras_disponibles`, `bloqueos`, `advertencias`, configuración, cuentas y metadatos de contabilizaciones pendientes/fallidas por rango. Configuración incluye `completitud_estructural`; `cobertura_rango.estado` se informa por separado como `pendiente` porque este diagnóstico aún no verifica que cada movimiento tenga exactamente una regla EFE aplicable. Si no hay una versión vigente al inicio, se publica una versión efectiva dentro del rango, faltan políticas o método, no hay auxiliares de efectivo configurados, la base indirecta no es calculable o existen líneas GL activas validadas sin fecha en auxiliares configurados, el diagnóstico marca `bloqueado`, lista las causas y devuelve `null` en todas las cifras de cuenta para evitar parciales ambiguos. Una versión que empieza exactamente en `desde` es la configuración inicial del rango y no cuenta como cambio dentro del intervalo.

Cuando se implemente el EFE oficial, las reglas de evento se resolverán por la identidad completa del posting `(origen_type, evento_key, rol_contable, plantilla_key, plantilla_version)`. No se debe aplicar una regla de una versión de plantilla a otra solo porque coincidan fuente, evento y rol; toda identidad sin regla exacta bloqueará la cobertura del rango. En el método indirecto también se clasificará cada movimiento de efectivo por evento; las reglas por cuenta R/N se usarán solo para ajustes operativos y no asignarán por defecto eventos sin clasificar. Las transferencias propias excluidas requerirán actividad explícita `transferencia_interna`. Sin cálculo uniforme de conversión extranjera y partidas no monetarias, esas políticas deberán bloquear el informe sin cifras. La migración `20261203220000_expand_cash_flow_rule_activities.rb` habilita la actividad nueva y los dos usos de reglas indirectas.

### Evaluación de cobertura del Estado de Flujo de Efectivo

`GET /reportes_contables/estado_flujo_efectivo/cobertura` usa los mismos filtros de rango que el diagnóstico: `periodo_fiscal_id`, o `desde` y `hasta`; al combinar período y rango, las fechas deben estar dentro del período fiscal. Requiere el permiso independiente `reportes_contables.read_estado_flujo_efectivo` y consulta con aislamiento `repeatable read`. El endpoint de diagnóstico anterior sigue disponible y conserva su propósito y respuesta.

Este endpoint es exclusivamente read-only y **no calcula ni devuelve importes, saldos ni totales financieros**. Informa `estado_cobertura`, `preparado_para_estado_oficial: false`, bloqueos, advertencias, versión y políticas publicadas, reglas con su identidad, y contadores de cobertura. Aunque todas las reglas cubran el rango, el estado solo puede ser `cobertura_completa_pendiente_calculo`: el EFE oficial aún no está implementado.

La cobertura se mide contra líneas de asientos activos y validados en los auxiliares de efectivo/equivalentes configurados y con fecha equivalente dentro del rango. Cada línea debe encontrar exactamente una regla de evento por la tupla completa `(fuente, evento, rol, plantilla_key, plantilla_version)`. Líneas manuales o sin identidad, identidades sin regla y reglas ambiguas bloquean el rango. Para corregirlas, los bloqueos incluyen IDs de detalle/asiento, fecha, cuenta e identidad observada; las muestras se limitan a 100 elementos e informan si quedaron truncadas. No se asigna actividad por descripción, cuenta, tercero, ni por omitir una regla.

La validación aplica la misma clasificación exacta de cada movimiento de efectivo tanto al método directo como al indirecto. En el método indirecto, las reglas por cuenta R/N se exponen solo como ajustes operativos; no cuentan como cobertura de movimientos de efectivo ni sustituyen reglas de evento. Las reglas `transferencia_interna` solo se consideran excluibles cuando la política publicada es `excluir_del_flujo`. Para las transferencias bancarias, el flujo crea postings separados para `transferencia_salida` y `transferencia_entrada`; el evaluador los agrupa por `(origen_type, origen_id)` y exige ambas identidades exactas, ambas fechas de contabilización y de asiento dentro del rango, una línea bancaria por pierna en una cuenta configurada y neto firmado cero entre ambas piernas. Si falta una pierna, una cuenta bancaria no está incluida o la otra pierna cae fuera del rango, bloquea e identifica el origen y los postings para remediación. Solo expone conteos, IDs, fechas e identidades, nunca el neto calculado.

También bloquea la ausencia de configuración efectiva, cambios de versión dentro del rango, políticas incompletas/no calculables, método o base indirecta no soportados, versiones con reglas legacy sin identidad exacta, falta de cuentas de efectivo, líneas de efectivo sin fecha equivalente y contabilizaciones pendientes/en proceso/fallidas por fecha dentro del rango. La política de moneda extranjera bloquea mientras no exista evidencia uniforme de tasa por movimiento; la política de partidas no monetarias bloquea únicamente en método indirecto, donde esos ajustes intervienen. Las líneas sin fecha no pueden ubicarse en el período, por lo que se reporta su bloqueo con IDs y conteos sin asociarlas a un rango específico.

Usa el permiso independiente `reportes_contables.read_estado_flujo_efectivo`; no reutiliza `read_balance_general` ni otros permisos. El diagnóstico consulta con aislamiento `repeatable read`. La configuración versionada requiere la migración `20261203200000_add_versioned_cash_flow_policies_and_rules.rb`; la verificación de instalación nueva debe esperar a resolver el schema drift conocido del repositorio, sin modificar `schema.rb` en esta entrega.
