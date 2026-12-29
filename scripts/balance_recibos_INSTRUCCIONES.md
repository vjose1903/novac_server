# Corrección de balances históricos de recibos

Paquete para Linux con Bash, `psql` de PostgreSQL 18 y GNU `sync`/`mktemp`.
Los tres archivos deben permanecer en la misma carpeta. Ejecute con un usuario
que pueda escribir en el directorio de respaldo y conectarse a la base.

Configure `PGHOST`, `PGPORT` y `PGUSER` según el servidor. Use `.pgpass` con
permisos `0600` para la contraseña. No incluya credenciales en el paquete.

## Vista previa

```bash
chmod +x corregir_balances_recibos.sh
./corregir_balances_recibos.sh production ADM_production /var/backups/novac/balances
```

Sin `--apply` solo se consulta. Sustituya `ADM_production` por el nombre real.
Para desarrollo use `development` y la base terminada en `_development`.
`CLIENTE_ID` y `LIMITE` permiten acotar el alcance; ambos valen `0` por defecto
(todos los clientes y recibos activos).

## Aplicar

Revise la vista previa y ejecute durante una ventana sin cambios en los
documentos históricos. El directorio debe estar en almacenamiento persistente.

```bash
./corregir_balances_recibos.sh production ADM_production /var/backups/novac/balances --apply
```

El ejecutor verifica el nombre de la base y el entorno. Crea un directorio
privado por ejecución y guarda `balances.csv` con los valores anteriores y
nuevos. Verifica el número de filas y sincroniza el archivo antes del cambio.
Solo actualiza recibos con balance existente, distinto al reconstruido, sin
alertas y con coincidencia exacta de ambos cálculos por factura. Los casos
sin balance o indeterminados no se modifican. La actualización es una sola
transacción; si falla, PostgreSQL revierte los cambios. El CSV se conserva.

La coincidencia de cálculos es evidencia, no una garantía frente a movimientos
históricos eliminados o editados sin auditoría. Conserve el CSV y el respaldo
normal de la base. El CSV identifica cada recibo por su `id` y guarda
`balance_anterior` y `balance_nuevo` para una eventual reversión revisada.
