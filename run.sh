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

warn() {
    printf '[run.sh][WARN] %s\n' "$*" >&2
}

err() {
    printf '[run.sh][ERROR] %s\n' "$*" >&2
}

usage() {
    cat <<'EOF'
Uso: ./run.sh [up|down|restart|logs|status|validate]

Subcomandos:
  up        Valida precondiciones, prepara directorios y levanta el stack esperando healthchecks (por defecto)
  down      Detiene y elimina los contenedores del stack (conserva datos de PostgreSQL)
  restart   Valida nuevos dominios/certificados y recrea Tomcat esperando healthchecks sin docker build
  logs      Muestra logs en tiempo real de los contenedores (acepta argumentos extra)
  status    Muestra el estado actual de los servicios y healthchecks
  validate  Ejecuta únicamente la validación de .env, server.xml, certificados y carpetas
EOF
}

strip_xml_comments() {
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
    ' "${SERVER_XML}" | tr '\n' ' '
}

extract_domains() {
    if [[ ! -f "${SERVER_XML}" ]]; then
        err "No se encontró ${SERVER_XML}."
        exit 1
    fi

    strip_xml_comments \
        | grep -oE '<Host[[:space:]][^>]*name="[^"]+"' \
        | sed -E 's/.*name="([^"]+)".*/\1/'
}

extract_ssl_hostnames() {
    strip_xml_comments \
        | grep -oE '<SSLHostConfig[[:space:]][^>]*hostName="[^"]+"' \
        | sed -E 's/.*hostName="([^"]+)".*/\1/' || true
}

validate_pem_file() {
    local domain="$1"
    local pem_file="$2"

    if ! command -v openssl >/dev/null 2>&1; then
        err "No se encontró 'openssl' en el host para validar ${pem_file}."
        return 1
    fi

    if ! openssl pkey -in "${pem_file}" -noout >/dev/null 2>&1; then
        err "El archivo ./certs/${domain}.pem no contiene una clave privada válida."
        return 1
    fi

    if ! openssl x509 -in "${pem_file}" -noout >/dev/null 2>&1; then
        err "El archivo ./certs/${domain}.pem no contiene un certificado X.509 válido."
        return 1
    fi

    if ! (
        tmp_dir=""
        trap '[[ -n "${tmp_dir}" ]] && rm -rf "${tmp_dir}"' EXIT
        tmp_dir="$(umask 077 && mktemp -d "${CERTS_DIR}/.validate.XXXXXX")" || exit 1
        CHECK_PASS="ValidateOnly_123!" openssl pkcs12 -export \
            -in "${pem_file}" \
            -inkey "${pem_file}" \
            -out "${tmp_dir}/check.p12" \
            -name "${domain}" \
            -passout env:CHECK_PASS >/dev/null 2>&1
    ); then
        err "La clave privada y el certificado en ./certs/${domain}.pem no coinciden criptográficamente."
        return 1
    fi
    return 0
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

    mapfile -t ssl_hosts < <(extract_ssl_hostnames)

    mkdir -p "${PROJECT_ROOT}/certs" "${PROJECT_ROOT}/logs" "${PROJECT_ROOT}/webapps" "${PROJECT_ROOT}/tomcat/conf/Catalina"

    local validation_errors=0
    for domain in "${domains[@]}"; do
        mkdir -p \
            "${PROJECT_ROOT}/logs/${domain}" \
            "${PROJECT_ROOT}/webapps/${domain}" \
            "${PROJECT_ROOT}/tomcat/conf/Catalina/${domain}"

        if ! printf '%s\n' "${ssl_hosts[@]}" | grep -Fxq "${domain}"; then
            err "Falta <SSLHostConfig hostName=\"${domain}\"> en ${SERVER_XML}."
            validation_errors=1
        fi

        if ! printf '%s\n' "${ssl_hosts[@]}" | grep -Fxq "*.${domain}"; then
            err "Falta <SSLHostConfig hostName=\"*.${domain}\"> en ${SERVER_XML}."
            validation_errors=1
        fi

        if [[ ! -s "${CERTS_DIR}/${domain}.pem" ]]; then
            err "Falta el certificado combinado requerido: ./certs/${domain}.pem"
            validation_errors=1
        elif ! validate_pem_file "${domain}" "${CERTS_DIR}/${domain}.pem"; then
            validation_errors=1
        fi
    done

    local ssl_host ssl_base_domain
    for ssl_host in "${ssl_hosts[@]}"; do
        [[ -z "${ssl_host}" ]] && continue
        ssl_base_domain="${ssl_host#\*.}"
        if ! printf '%s\n' "${domains[@]}" | grep -Fxq "${ssl_base_domain}"; then
            err "Bloque <SSLHostConfig hostName=\"${ssl_host}\"> huérfano en ${SERVER_XML}: no existe un <Host name=\"${ssl_base_domain}\"> activo."
            validation_errors=1
        fi
    done

    if [[ "${validation_errors}" -ne 0 ]]; then
        err "Corrige los errores de certificados o bloques SSLHostConfig antes de continuar (para pruebas locales usa ./scripts/generate-dev-certs.sh)."
        exit 1
    fi

    local pem_file pem_base pem_domain
    shopt -s nullglob
    local all_pem_files=("${CERTS_DIR}"/*.pem)
    shopt -u nullglob

    for pem_file in "${all_pem_files[@]}"; do
        pem_base="$(basename "${pem_file}")"
        pem_domain="${pem_base%.pem}"
        if ! printf '%s\n' "${domains[@]}" | grep -Fxq "${pem_domain}"; then
            warn "Certificado huérfano detectado: ./certs/${pem_base} no corresponde a ningún <Host> activo en tomcat/conf/server.xml (será ignorado)."
        fi
    done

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
        info "Levantando PostgreSQL y Apache Tomcat 9 (esperando healthchecks)..."
        docker compose up -d --wait "$@"
        docker compose ps
        ;;
    down)
        resolve_uid_gid
        info "Deteniendo contenedores del stack..."
        docker compose down "$@"
        ;;
    restart)
        validate_and_prepare
        info "Recreando contenedor Tomcat (esperando healthcheck) para aplicar cambios sin docker build..."
        docker compose up -d --force-recreate --wait tomcat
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
