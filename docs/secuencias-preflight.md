# Secuencias de documentos: preflight de SOLO LECTURA

Consultas para revisar en cada instalacion ANTES de desplegar. Son exclusivamente `SELECT`: no modifican datos. Ejecutarlas
con un usuario de solo lectura (o dentro de `BEGIN READ ONLY; ... ROLLBACK;`) y guardar el resultado como evidencia. Fueron
validadas solo en sintaxis contra una base aislada con datos sinteticos; nunca se ejecutaron contra una base real.

## Contexto (que garantiza el codigo)

- `secuencia_facturas` guarda el ultimo numero usado por `tipo_factura_id`. No tiene indice unico ni se identifica por el `id` de la fila.
- Conduce (15), produccion (16) y recibo (17) leen el numero con `SecuenciaFactura.find_secuencia(tipo)` y lo incrementan con `updateSecuencias(tipo)`:
  ambos buscan por `tipo_factura_id` y, si hay filas repetidas del tipo, usan la de MENOR `id`. El incremento es `FOR UPDATE` dentro de la
  transaccion del documento (si esta se revierte el numero no se consume). Conduce y produccion bloquean la fila antes de leer el numero;
  el recibo la bloquea en `bloquear_para_cobro` (orden de locks: cliente, facturas por id, secuencia).
- Facturas y notas serializan la asignacion con `pg_advisory_xact_lock(874310237)` dentro de la transaccion de creacion y leen la secuencia
  por `tipo_factura_id` (facturas: el de `FACTURA_DE` si viene, si no el del tipo de factura; notas: `tipo_factura.secuencia_factura`).
- Secuencia inexistente: el documento responde 409 sin escribir (antes fallaba con un error 500 despues de guardar).
- Historia: hasta e0b7c15c `updateSecuencias` incrementaba por `id` de la fila mientras `find_secuencia` leia por `tipo_factura_id`; solo coincidian si `id == tipo_factura_id`.

## 1. Secuencias existentes y si el id coincide con el tipo

```sql
SELECT sf.id, sf.tipo_factura_id, tf.descripcion, tf.key, tf.serie, sf.secuencia,
       (sf.id = sf.tipo_factura_id) AS id_igual_a_tipo
FROM secuencia_facturas sf
LEFT JOIN tipo_facturas tf ON tf.id = sf.tipo_factura_id
ORDER BY sf.tipo_factura_id, sf.id;
```
Esperado: una fila por tipo. `id_igual_a_tipo = false` es valido ahora (el codigo ya no depende de ello); solo informa.

## 2. Tipos repetidos (riesgo: dos filas para el mismo tipo)

```sql
SELECT tipo_factura_id, COUNT(*) AS filas, ARRAY_AGG(id ORDER BY id) AS ids, ARRAY_AGG(secuencia ORDER BY id) AS valores
FROM secuencia_facturas
GROUP BY tipo_factura_id
HAVING COUNT(*) > 1;
```
Esperado: 0 filas. Si hay repetidas, el codigo usa la de menor `id`; las demas son basura que deberia depurarse con un procedimiento aprobado (no se hace aqui).

## 3. Tipos obligatorios sin secuencia (15 conduce, 16 produccion, 17 recibo)

```sql
SELECT t.tipo AS tipo_factura_id
FROM (VALUES (15), (16), (17)) AS t(tipo)
LEFT JOIN secuencia_facturas sf ON sf.tipo_factura_id = t.tipo
WHERE sf.id IS NULL;
```
Esperado: 0 filas. Con una fila faltante, ese documento responde 409 hasta que exista la secuencia.

## 4. Filas cuyo id coincide con el tipo de OTRA fila (el caso que rompia la busqueda por id)

```sql
SELECT a.id AS id_fila, a.tipo_factura_id AS tipo_de_la_fila, b.id AS fila_del_tipo_igual_a_ese_id, b.secuencia
FROM secuencia_facturas a
JOIN secuencia_facturas b ON b.tipo_factura_id = a.id
WHERE a.tipo_factura_id <> a.id;
```
Informativo: cada fila devuelta es una instalacion donde buscar por `id` habria incrementado la secuencia equivocada.

## 5. Secuencia por debajo del mayor numero emitido (riesgo de repetir)

```sql
SELECT 'recibo (17)' AS documento, (SELECT MAX(secuencia) FROM secuencia_facturas WHERE tipo_factura_id = 17) AS secuencia, MAX(numero_recibo) AS max_numero FROM recibos_ingresos
UNION ALL
SELECT 'conduce (15)', (SELECT MAX(secuencia) FROM secuencia_facturas WHERE tipo_factura_id = 15), MAX(numero_conduce) FROM cabecera_conduces
UNION ALL
SELECT 'produccion (16)', (SELECT MAX(secuencia) FROM secuencia_facturas WHERE tipo_factura_id = 16), MAX(numero) FROM producciones;
```
Esperado: `secuencia >= max_numero`. Una secuencia menor repetiria numeros. Mayor (huecos) es normal si hubo documentos anulados/borrados.

```sql
-- Facturas y notas por tipo (informativo: la secuencia de facturas puede ser la de FACTURA_DE, no la del tipo de la factura).
SELECT sf.tipo_factura_id, sf.secuencia,
       (SELECT MAX(numero_factura) FROM cabecera_facturas c WHERE c.tipo_factura_id = sf.tipo_factura_id) AS max_numero_factura,
       (SELECT MAX(numero_documento) FROM notas n WHERE n.tipo_factura_id = sf.tipo_factura_id) AS max_numero_nota
FROM secuencia_facturas sf
ORDER BY sf.tipo_factura_id;
```

## 6. Numeros repetidos en documentos

```sql
SELECT numero_recibo, COUNT(*) FROM recibos_ingresos WHERE numero_recibo IS NOT NULL GROUP BY numero_recibo HAVING COUNT(*) > 1;
SELECT numero_conduce, COUNT(*) FROM cabecera_conduces WHERE numero_conduce IS NOT NULL GROUP BY numero_conduce HAVING COUNT(*) > 1;
SELECT numero, COUNT(*) FROM producciones WHERE numero IS NOT NULL GROUP BY numero HAVING COUNT(*) > 1;
SELECT tipo_factura_id, numero_factura, COUNT(*) FROM cabecera_facturas WHERE numero_factura IS NOT NULL GROUP BY tipo_factura_id, numero_factura HAVING COUNT(*) > 1;
SELECT tipo_factura_id, numero_documento, COUNT(*) FROM notas WHERE numero_documento IS NOT NULL GROUP BY tipo_factura_id, numero_documento HAVING COUNT(*) > 1;
SELECT numero_comprobante, COUNT(*) FROM cabecera_facturas WHERE numero_comprobante IS NOT NULL AND numero_comprobante <> '' AND estado = true GROUP BY numero_comprobante HAVING COUNT(*) > 1;
SELECT numero_comprobante, COUNT(*) FROM notas WHERE numero_comprobante IS NOT NULL AND numero_comprobante <> '' GROUP BY numero_comprobante HAVING COUNT(*) > 1;
```
Esperado: 0 filas en todas. Filas devueltas son duplicados historicos (probablemente de la carrera previa en conduce/produccion, que leian el numero sin lock): requieren decision del negocio, no se corrigen automaticamente.

## 7. Huecos en la numeracion

```sql
-- Recibos: numeros faltantes entre 1 y el maximo (repetir cambiando tabla/columna para conduces y producciones).
SELECT g AS numero_faltante
FROM generate_series(1, (SELECT COALESCE(MAX(numero_recibo), 0) FROM recibos_ingresos)) AS g
WHERE NOT EXISTS (SELECT 1 FROM recibos_ingresos r WHERE r.numero_recibo = g)
ORDER BY g
LIMIT 200;

SELECT g AS numero_faltante
FROM generate_series(1, (SELECT COALESCE(MAX(numero_conduce), 0) FROM cabecera_conduces)) AS g
WHERE NOT EXISTS (SELECT 1 FROM cabecera_conduces c WHERE c.numero_conduce = g)
ORDER BY g
LIMIT 200;

SELECT g AS numero_faltante
FROM generate_series(1, (SELECT COALESCE(MAX(numero), 0) FROM producciones)) AS g
WHERE NOT EXISTS (SELECT 1 FROM producciones p WHERE p.numero = g)
ORDER BY g
LIMIT 200;
```
Informativo: los recibos anulados eliminan su fila (el numero queda como hueco). Un hueco no es un error; un duplicado (consulta 6) si.

## Decisiones pendientes

- Indice unico en `secuencia_facturas(tipo_factura_id)`: no se crea (requiere que la consulta 2 devuelva 0 filas en todas las instalaciones; migracion a coordinar).
- Depuracion de duplicados historicos de numeros (consulta 6): decision de negocio.
