#!/usr/bin/env bash
set -euo pipefail

uso() {
  echo "Uso: $0 development|production BASE DIRECTORIO_RESPALDO [--apply]" >&2
  echo 'Sin --apply solo genera el resumen de lectura. Configure PGHOST, PGPORT y PGUSER.' >&2
  exit 2
}

[[ $# -eq 3 || $# -eq 4 ]] || uso
entorno=$1
base=$2
directorio=$3
modo=${4:-}
[[ $entorno == development || $entorno == production ]] || uso
[[ $base != *[!a-zA-Z0-9_]* && $base == *_"$entorno" ]] || uso
[[ $directorio == /* && $directorio != *[[:space:]]* ]] || uso
[[ -z $modo || $modo == --apply ]] || uso
command -v psql >/dev/null || { echo 'Falta psql en PATH.' >&2; exit 1; }
dir_script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
sql="$dir_script/preview_balance_recibos.psql"
[[ -r $sql ]] || { echo "No se encuentra $sql" >&2; exit 1; }

# Por defecto se revisan todos los recibos activos; estas variables permiten acotar el alcance.
cliente=${CLIENTE_ID:-0}
limite=${LIMITE:-0}
[[ $cliente != *[!0-9]* && $limite != *[!0-9]* ]] || uso
opciones=(-X -v ON_ERROR_STOP=1 -d "$base" -v "cliente_id=$cliente" -v "limite=$limite"
          -v "entorno=$entorno" -v "base_esperada=$base")

if [[ $modo != --apply ]]; then
  exec psql "${opciones[@]}" -v resumen=true -f "$sql"
fi

command -v sync >/dev/null || { echo 'Falta sync en PATH.' >&2; exit 1; }
umask 077
mkdir -p -- "$directorio"
directorio_ejecucion=$(mktemp -d "$directorio/balance-recibos-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")
export NOVAC_BALANCE_BACKUP_FILE="$directorio_ejecucion/balances.csv"
echo "Respaldo: $NOVAC_BALANCE_BACKUP_FILE"
psql "${opciones[@]}" -v aplicar=true -v "respaldo=$NOVAC_BALANCE_BACKUP_FILE" -f "$sql"
echo "Proceso finalizado. Conserve el respaldo: $NOVAC_BALANCE_BACKUP_FILE"
