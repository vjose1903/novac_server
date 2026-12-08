#!/bin/sh
# Crea la BD aislada (schema + seed del repo + datos sinteticos E2E). uso: E2E_PASSWORD=<clave de prueba> db-e2e.sh  (variables: ver common.sh)
set -e
: "${E2E_PASSWORD:?defina E2E_PASSWORD (clave sintetica para los usuarios e2e_*)}"
. "$(dirname "$0")/common.sh"
prepare_work
docker exec "$E2E_DB_CONTAINER" psql -U "$E2E_PG_USER" -d postgres -c "DROP DATABASE IF EXISTS $E2E_DB_NAME" -c "CREATE DATABASE $E2E_DB_NAME" >/dev/null
docker exec "$E2E_DB_CONTAINER" psql -U "$E2E_PG_USER" -d "$E2E_DB_NAME" -c "CREATE EXTENSION IF NOT EXISTS unaccent" -c "CREATE OR REPLACE FUNCTION immutable_unaccent(text) RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS \$\$ SELECT public.unaccent('public.unaccent', \$1) \$\$" >/dev/null
run() { docker run --rm --network "$E2E_DOCKER_NET" --dns 127.0.0.1 -v "$WORK_BE":/usr/src/novac_server -v "$DIR":/e2e:ro -w /usr/src/novac_server -e DISABLE_SPRING=1 -e DATABASE_URL="postgresql://$E2E_PG_USER:$E2E_PG_PASSWORD@$E2E_DB_CONTAINER:5432/$E2E_DB_NAME" -e RAILS_ENV=test -e ALMACEN=TST -e FRAGA=e2e -e TULU=e2e -e DGII_STATUS_API_KEY=x -e FIREBASE_PROJECT_ID=demo-novac-e2e -e E2E_PASSWORD="$E2E_PASSWORD" novac-server-agrodemi-dev:latest sh -c "$*"; }
run "bundle exec rails db:schema:load && bundle exec rails db:seed && bundle exec rails runner /e2e/seed_e2e.rb"
