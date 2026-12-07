#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${PROJECT_ROOT}"

ENV_FILE="${PROJECT_ROOT}/.env"
SERVER_XML="${PROJECT_ROOT}/tomcat/conf/server.xml"
CERTS_DIR="${PROJECT_ROOT}/certs"

info() {
    printf '[run.sh] %s\n' "$*"
}

err() {
    printf '[run.sh][ERROR] %s\n' "$*" >&2
}

usage() {
    cat <<'EOF'
Uso: ./run.sh [up|down|restart|logs|status|validate]

Subcomandos:
  up        Valida precondiciones, prepara directorios y levanta el stack (por defecto)
  down      Detiene y elimina los contenedores del stack (conserva datos de PostgreSQL)
  restart   Valida nuevos dominios/certificados y recrea Tomcat sin docker build
  logs      Muestra logs en tiempo real de los contenedores (acepta argumentos extra)
  status    Muestra el estado actual de los servicios y healthchecks
  validate  Ejecuta únicamente la validación de .env, server.xml, certificados y carpetas
EOF
}

extract_domains() {
    if [[ ! -f "${SERVER_XML}" ]]; then
        err "No se encontró ${SERVER_XML}."
        exit 1
    fi

    awk '
      BEGIN { in_comment = 0 }
      {
        line = $0
        while (in_comment || match(line, /<!--/)) {
          if (in_comment) {
            if (match(line, /-->/)) {
              line = substr(line, RSTART + 3)
              in_comment = 0
            } else {
              line = ""
              break
            }
          } else {
            prefix = substr(line, 1, RSTART - 1)
            rest = substr(line, RSTART + 4)
            if (match(rest, /-->/)) {
              line = prefix substr(rest, RSTART + 3)
            } else {
              line = prefix
              in_comment = 1
              break
            }
          }
        }
        print line
      }
    ' "${SERVER_XML}" \
        | tr '\n' ' ' \
        | grep -oE '<Host[[:space:]][^>]*name="[^"]+"' \
        | sed -E 's/.*name="([^"]+)".*/\1/'
}

read_env_var() {
    local key="$1"
    local val=""
    if [[ -f "${ENV_FILE}" ]]; then
        val="$(grep -E "^[[:space:]]*${key}=" "${ENV_FILE}" | tail -n 1 | cut -d'=' -f2- | sed -E 's/^[[:space:]]*//; s/[[:space:]]*$//; s/^"(.*)"$/\1/; s/^'\''(.*)'\''$/\1/' || true)"
    fi
    printf '%s' "${val}"
}

resolve_uid_gid() {
    local env_uid env_gid host_uid host_gid
    env_uid="$(read_env_var TOMCAT_UID)"
    env_gid="$(read_env_var TOMCAT_GID)"

    host_uid="$(id -u 2>/dev/null || echo 1000)"
    host_gid="$(id -g 2>/dev/null || echo 1000)"

    # En entornos MSYS/Git Bash sobre Windows id -u supera 65534; usar 1000 por defecto
    if [[ "${host_uid}" -gt 65534 ]]; then
        host_uid=1000
    fi
    if [[ "${host_gid}" -gt 65534 ]]; then
        host_gid=1000
    fi

    export TOMCAT_UID="${env_uid:-${host_uid}}"
    export TOMCAT_GID="${env_gid:-${host_gid}}"
}

validate_and_prepare() {
    if [[ ! -f "${ENV_FILE}" ]]; then
        err "No existe el archivo .env. Copia .env.example a .env y configura las contraseñas."
        exit 1
    fi

    local ssl_pass pg_pass pg_user pg_db
    ssl_pass="$(read_env_var SSL_KEYSTORE_PASSWORD)"
    pg_pass="$(read_env_var POSTGRES_PASSWORD)"
    pg_user="$(read_env_var POSTGRES_USER)"
    pg_db="$(read_env_var POSTGRES_DB)"

    if [[ -z "${ssl_pass}" || "${ssl_pass}" == "CHANGE_ME_STRONG_SSL_PASS" || "${#ssl_pass}" -lt 6 ]]; then
        err "Define un SSL_KEYSTORE_PASSWORD válido (mínimo 6 caracteres, distinto al de ejemplo) en .env."
        exit 1
    fi

    if [[ -z "${pg_pass}" || "${pg_pass}" == "CHANGE_ME_STRONG_DB_PASS" || -z "${pg_user}" || -z "${pg_db}" ]]; then
        err "Define POSTGRES_DB, POSTGRES_USER y un POSTGRES_PASSWORD válido en .env."
        exit 1
    fi

    resolve_uid_gid

    mapfile -t domains < <(extract_domains)
    if [[ "${#domains[@]}" -eq 0 ]]; then
        err "No se detectaron bloques <Host name=\"...\"> activos en ${SERVER_XML}."
        exit 1
    fi

    mkdir -p "${PROJECT_ROOT}/certs" "${PROJECT_ROOT}/logs" "${PROJECT_ROOT}/webapps" "${PROJECT_ROOT}/tomcat/conf/Catalina"

    local missing_certs=0
    for domain in "${domains[@]}"; do
        mkdir -p \
            "${PROJECT_ROOT}/logs/${domain}" \
            "${PROJECT_ROOT}/webapps/${domain}" \
            "${PROJECT_ROOT}/tomcat/conf/Catalina/${domain}"

        if [[ ! -s "${CERTS_DIR}/${domain}.pem" ]]; then
            err "Falta el certificado combinado requerido: ./certs/${domain}.pem"
            missing_certs=1
        fi
    done

    if [[ "${missing_certs}" -ne 0 ]]; then
        err "Coloca los certificados .pem faltantes en ./certs/ (o ejecuta ./scripts/generate-dev-certs.sh para entorno local)."
        exit 1
    fi

    docker compose config -q
    info "Validación superada para dominios (${domains[*]}) con UID:GID=${TOMCAT_UID}:${TOMCAT_GID}."
}

cmd="${1:-up}"
if [[ "$#" -gt 0 ]]; then
    shift
fi

case "${cmd}" in
    up)
        validate_and_prepare
        info "Levantando PostgreSQL y Apache Tomcat 9..."
        docker compose up -d "$@"
        docker compose ps
        ;;
    down)
        resolve_uid_gid
        info "Deteniendo contenedores del stack..."
        docker compose down "$@"
        ;;
    restart)
        validate_and_prepare
        info "Recreando contenedor Tomcat para aplicar cambios de server.xml / logging.properties / certificados sin docker build..."
        docker compose up -d --force-recreate tomcat
        docker compose ps
        ;;
    logs)
        resolve_uid_gid
        docker compose logs -f "$@"
        ;;
    status)
        resolve_uid_gid
        docker compose ps "$@"
        ;;
    validate)
        validate_and_prepare
        ;;
    -h|--help|help)
        usage
        ;;
    *)
        err "Subcomando desconocido: ${cmd}"
        usage
        exit 1
        ;;
esac
