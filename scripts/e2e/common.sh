# Comun a start-be.sh y db-e2e.sh (se hace `.`). Todas las variables son OBLIGATORIAS (sin defaults con credenciales ni nombres reales).
: "${E2E_PG_USER:?defina E2E_PG_USER (usuario Postgres del contenedor de pruebas)}"
: "${E2E_PG_PASSWORD:?defina E2E_PG_PASSWORD}"
: "${E2E_DB_CONTAINER:?defina E2E_DB_CONTAINER (contenedor Postgres de pruebas)}"
: "${E2E_DB_NAME:?defina E2E_DB_NAME (BD aislada, p.ej. novac_e2e)}"
: "${E2E_DOCKER_NET:?defina E2E_DOCKER_NET (red docker del contenedor de pruebas)}"
: "${E2E_WORK_DIR:?defina E2E_WORK_DIR (directorio de trabajo fuera de los repos)}"
# Validacion de destino ANTES de cualquier DROP/DELETE: solo BD/contenedores de pruebas.
case "$E2E_DB_NAME" in postgres|template*|*dev*|*prod*) echo "ERROR: E2E_DB_NAME '$E2E_DB_NAME' no permitido (postgres/template*/desarrollo/produccion)"; exit 1;; esac
echo "$E2E_DB_NAME" | grep -Eq '^novac_(e2e|qa)[a-z0-9_]*$' || { echo "ERROR: E2E_DB_NAME '$E2E_DB_NAME' debe cumplir ^novac_(e2e|qa)[a-z0-9_]*\$"; exit 1; }
case "$E2E_DB_CONTAINER" in novac-*) ;; *) echo "ERROR: E2E_DB_CONTAINER '$E2E_DB_CONTAINER' debe empezar por novac-"; exit 1;; esac
case "$E2E_DB_CONTAINER" in *prod*|*dev*) echo "ERROR: E2E_DB_CONTAINER '$E2E_DB_CONTAINER' parece de desarrollo/produccion"; exit 1;; esac
case "$E2E_WORK_DIR" in /*) ;; *) echo "ERROR: E2E_WORK_DIR debe ser una ruta absoluta"; exit 1;; esac
DIR=$(cd "$(dirname "$0")" && pwd); REPO=${E2E_REPO_SRC:-$(cd "$DIR/../.." && pwd)}; WORK_BE="$E2E_WORK_DIR/be"
# Copia por ALLOWLIST del repo: solo lo que Rails necesita (app, bin, config, db/schema+seeds+migrate, lib, Gemfile*, Rakefile, config.ru, public/robots.txt).
# Todo lo demas (secrets, .env, .git, docker-compose*, dgii_signature_microservice, volcados .sql, certificados, credenciales) NO se copia.
# Excepciones explicitas dentro de las carpetas permitidas (primero gana): credenciales de Google, claves/certificados, compose, config/nginx, credentials*, master.key.
prepare_work() {
  rm -rf "$WORK_BE"; mkdir -p "$WORK_BE/log" "$WORK_BE/tmp"
  rsync -a \
    --exclude='google_api_credentials*' --exclude='*.p12' --exclude='*.pfx' --exclude='*.pem' --exclude='*.key' --exclude='*.crt' --exclude='firma-digital*' \
    --exclude='docker-compose*' --exclude='credentials*' --exclude='master.key' --exclude='.env*' --exclude='secrets' --exclude='*.sql' --exclude='*.sql.bz2' \
    --exclude=/config/nginx --exclude=/config/initializers/google --exclude=dgii_signature_microservice --exclude=node_modules --exclude=.git \
    --include=/app --include='/app/***' --include=/bin --include='/bin/***' --include=/config --include='/config/***' --include=/lib --include='/lib/***' \
    --include=/db --include=/db/schema.rb --include=/db/seeds.rb --include=/db/migrate --include='/db/migrate/***' \
    --include=/Gemfile --include=/Gemfile.lock --include=/Rakefile --include=/config.ru --include=/public --include=/public/robots.txt \
    --exclude='*' "$REPO/" "$WORK_BE/"
  mkdir -p "$WORK_BE/log" "$WORK_BE/tmp"
  verify_work || { rm -rf "$WORK_BE"; echo "ERROR: la copia del BE contiene archivos sensibles (copia eliminada)"; return 1; }
}
# Falla (return 1) si la copia contiene archivos sensibles: por nombre, por contenido y por firma binaria (DER/PKCS12 = bytes 30 82).
verify_work() {
  find "$WORK_BE" \( -iname 'google_api_credentials*' -o -iname '*.p12' -o -iname '*.pfx' -o -iname '*.pem' -o -iname '*.key' -o -iname 'docker-compose*' -o -iname 'credentials*' -o -iname '.env*' -o -name secrets -o -name dgii_signature_microservice -o -name '*.sql' \) | grep -q . && return 1
  grep -rlE '"private_key"|"type": *"service_account"|BEGIN (RSA )?PRIVATE KEY' "$WORK_BE" >/dev/null 2>&1 && return 1
  find "$WORK_BE" -type f | while read -r f; do [ "$(head -c2 "$f" | od -An -tx1 | tr -d ' \n')" = 3082 ] && echo "$f"; done | grep -q . && return 1
  return 0
}
