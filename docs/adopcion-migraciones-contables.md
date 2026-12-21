# Actualización desde ADM a contabilidad

La rama ADM ya contiene las tablas históricas de contabilidad, pero puede carecer
de sus versiones en `schema_migrations`. Ejecutar `db:migrate` directamente
intentaría recrearlas. No edite migraciones históricas ni inserte versiones a mano.
El manifiesto está fijado al esquema ADM indicado en
`lib/contabilidad/adopcion_historica/adm_manifest.json`; contiene las huellas de
las migraciones y la estructura esperada de las tablas afectadas.

## Procedimiento

1. Prepare una copia aislada y verifique respaldo y restauración. Programe una
   ventana sin escrituras ni migraciones concurrentes. Identifique la base y la
   versión desplegada antes de ejecutar cualquier comando.
2. Ejecute `bin/rails contabilidad:migraciones_historicas:preflight`.
   `new` indica una instalación sin las tablas históricas: use la ruta normal
   de migraciones. `applied` indica que las versiones ya están registradas.
   `blocked` requiere investigar las diferencias; no continúe con la adopción.
   `adoptable` indica equivalencia estructural, sujeta a las atestaciones de datos.
3. Las conversiones históricas eliminaron columnas de origen o sobrescribieron
   valores. La estructura actual no demuestra por sí sola que los datos se
   hayan conservado. Un responsable debe contrastar cada versión indicada en
   `attestation_required` con el respaldo anterior o evidencia equivalente:
   relaciones de cuentas, combos, fechas de pagos y transferencias, fechas de
   anulaciones y valores iniciales de can_pagar. Documente las comprobaciones
   por versión. Si no hay evidencia suficiente, no adopte.
4. Cree un archivo JSON de evidencia fuera del repositorio. Formato:

   ```json
   {
     "reviewer": "responsable identificado",
     "versions": {
       "20230427132943": {
         "approved": true,
         "reference": "evidencia-cuentas.txt",
         "sha256": "huella SHA256 del archivo de evidencia"
       }
     }
   }
   ```

   Incluya todas las versiones solicitadas. Cada referencia debe existir y su
   huella debe coincidir. La herramienta verifica archivos y registra la
   atestación; la veracidad de la revisión corresponde al responsable.
5. Solo tras aprobarla, ejecute:
   `EVIDENCIA_ADOPCION=/ruta/evidencia.json CONFIRMAR_ADOPCION=ADOPTAR_HISTORICAS bin/rails contabilidad:migraciones_historicas:adoptar`.
   Registra únicamente versiones pendientes, después de verificar columnas,
   índices, claves y restricciones bajo bloqueo, con registro de auditoría.
   No transforma datos de negocio. Guarde el identificador devuelto.
6. Ejecute `bin/rails db:migrate` en la copia aislada y compruebe el esquema y
   los flujos afectados. Una adopción no sustituye la validación de las
   migraciones posteriores.

## Reversión de marcas

Antes de ejecutar migraciones posteriores, y solo si el esquema y las versiones
siguen coincidiendo, se pueden retirar las marcas con
`ID_ADOPCION=<id> CONFIRMAR_ADOPCION=REVERTIR_HISTORICAS bin/rails contabilidad:migraciones_historicas:revertir`.
La evidencia queda registrada. Esto no revierte datos ni estructuras. Si ya
hubo migraciones posteriores, utilice el plan de restauración verificado.

La migración aditiva `20261219100000` crea o verifica la tabla de auditoría.
Su reversión se bloquea para conservar la evidencia, incluso en instalaciones nuevas.

La migración `20261219200000` reconcilia las funciones y triggers de notificación
DGII y el índice único de roles. Crea los objetos ausentes y bloquea definiciones
existentes distintas. Si hay roles activos duplicados, la creación del índice
falla y requiere revisión. Su reversión se bloquea porque los objetos pueden
haber existido antes de migrar.
