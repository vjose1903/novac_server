#!/bin/sh
# BE de pruebas E2E contra la BD aislada. Firestore = proxy local (emulador); sin salida a internet y sin secretos.
# uso: start-be.sh <nombre-contenedor> <puerto-local> [FIREBASE_EMPRESA_ID]   (variables: ver common.sh)
NAME=$1; PORT=$2; EMP=$3
. "$(dirname "$0")/common.sh" || exit 1
if [ -d "$WORK_BE/app" ]; then verify_work || { rm -rf "$WORK_BE"; echo "ERROR: copia con archivos sensibles (eliminada)"; exit 1; }; else prepare_work || exit 1; fi   # los BE comparten la copia, siempre re-verificada
docker rm -f "$NAME" >/dev/null 2>&1
# --dns 127.0.0.1: los nombres de internet NO resuelven (los de contenedores si, por el DNS embebido).
# FIREBASE_PROJECT_ID fijo al proyecto demo del emulador. FIREBASE_SERVICE_ACCOUNT no existe: secrets/ no esta en la copia.
docker run -d --name "$NAME" --network "$E2E_DOCKER_NET" --dns 127.0.0.1 --add-host host.docker.internal:host-gateway -p 127.0.0.1:$PORT:3000 \
  -v "$WORK_BE":/usr/src/novac_server -v "$DIR":/e2e:ro -w /usr/src/novac_server \
  -e DISABLE_SPRING=1 -e DATABASE_URL="postgresql://$E2E_PG_USER:$E2E_PG_PASSWORD@$E2E_DB_CONTAINER:5432/$E2E_DB_NAME" -e E2E_DB_HOST="$E2E_DB_CONTAINER" -e RAILS_ENV=test -e ALMACEN=TST -e FRAGA=e2e -e TULU=e2e -e DGII_STATUS_API_KEY=x \
  ${EMP:+-e FIREBASE_EMPRESA_ID="$EMP"} -e E2E_FE_ORIGIN=${E2E_FE_ORIGIN:-http://localhost:5230} ${E2E_EXTRA_ENV:+$E2E_EXTRA_ENV} -e E2E_PROXY_PORT=${E2E_PROXY_PORT:-8086} -e FIREBASE_PROJECT_ID=demo-novac-e2e -e E2E_FIRESTORE_URL=http://host.docker.internal:${E2E_PROXY_PORT:-8086} \
  novac-server-agrodemi-dev:latest ruby /e2e/launch.rb
