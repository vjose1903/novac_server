#!/usr/bin/env bash
set -euo pipefail

# Crea y elimina exclusivamente recursos efímeros de este proceso.
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
rails_image=${NOVAC_QA_RAILS_IMAGE:-novac-server-agrodemi-dev:latest}
pg_image=${NOVAC_QA_POSTGRES_IMAGE:-postgres:18.6}
token=$(openssl rand -hex 8)
password=$(openssl rand -hex 24)
network="novac_qa_pilot_${token}"
database="novac_qa_pilot_${token}"
pg_id=''
network_id=''

cleanup() {
  if [[ -n "$pg_id" ]]; then docker rm -f "$pg_id" >/dev/null 2>&1 || true; fi
  if [[ -n "$network_id" ]]; then docker network rm "$network_id" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# No se descargan imágenes ni se publican puertos.
docker image inspect "$rails_image" "$pg_image" >/dev/null
network_id=$(docker network create --internal "$network")
pg_id=$(docker run -d --pull=never --network "$network_id" --network-alias qa-postgres \
  --tmpfs /var/lib/postgresql -e PGDATA=/var/lib/postgresql/18/docker \
  -e POSTGRES_USER=qa_pilot -e POSTGRES_PASSWORD="$password" -e POSTGRES_DB="$database" "$pg_image")

ready=false
for ((i=0; i<60; i++)); do
  if docker exec "$pg_id" pg_isready -h 127.0.0.1 -U qa_pilot -d "$database" >/dev/null 2>&1; then ready=true; break; fi
  sleep 1
done
if [[ "$ready" != true ]]; then echo 'PostgreSQL QA no respondió.' >&2; exit 1; fi

ip=$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$pg_id")
[[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Dirección QA inválida.' >&2; exit 1; }
export DATABASE_URL="postgresql://qa_pilot:${password}@qa-postgres:5432/${database}"
export NOVAC_QA_PG_ADDRESS="${ip}/32"
run_rails() {
  docker run --rm --pull=never --network "$network_id" --read-only \
    --tmpfs /tmp --tmpfs /usr/src/novac_server/tmp --tmpfs /usr/src/novac_server/log \
    -v "$repo:/usr/src/novac_server:ro" -e DATABASE_URL -e NOVAC_QA_PG_ADDRESS \
    -e DISABLE_SPRING=1 -e RAILS_ENV=test -e ALMACEN=QA -e NOVAC_QA_PILOTO=true \
    -e NOVAC_REVALUACION_AUXILIARES_FX_HABILITADA=true \
    -e NOVAC_TEST_CHEQUES_RECIBIDOS=1 \
    -e API_BASE_URL_DGII_MICROSERVICE=http://127.0.0.1:1 \
    "$rails_image" bundle exec "$@"
}
run_rails rails runner scripts/contabilidad/preparar_piloto_qa.rb
run_rails rails test test/services/contabilidad/piloto_contable_fiscal_test.rb
