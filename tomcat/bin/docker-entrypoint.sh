#!/usr/bin/env bash
set -euo pipefail

CERTS_RO_DIR="/usr/local/tomcat/certs-ro"
SSL_RUNTIME_DIR="/run/tomcat-ssl"
SERVER_XML="/usr/local/tomcat/conf/server.xml"

log() {
    printf '[tomcat-entrypoint] %s\n' "$*"
}

warn() {
    printf '[tomcat-entrypoint][WARN] %s\n' "$*" >&2
}

err() {
    printf '[tomcat-entrypoint][ERROR] %s\n' "$*" >&2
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

extract_active_domains() {
    strip_xml_comments \
        | grep -oE '<Host[[:space:]][^>]*name="[^"]+"' \
        | sed -E 's/.*name="([^"]+)".*/\1/'
}

if [[ -z "${SSL_KEYSTORE_PASSWORD:-}" ]]; then
    err "La variable SSL_KEYSTORE_PASSWORD no está definida."
    exit 1
fi

if [[ "${#SSL_KEYSTORE_PASSWORD}" -lt 6 ]]; then
    err "SSL_KEYSTORE_PASSWORD debe tener al menos 6 caracteres para PKCS12/keytool."
    exit 1
fi

export SSL_KEYSTORE_PASSWORD

if [[ ! -d "${CERTS_RO_DIR}" ]]; then
    err "No existe el directorio de certificados montado en ${CERTS_RO_DIR}."
    exit 1
fi

if [[ ! -d "${SSL_RUNTIME_DIR}" || ! -w "${SSL_RUNTIME_DIR}" ]]; then
    err "El directorio tmpfs ${SSL_RUNTIME_DIR} no existe o no tiene permisos de escritura para UID=$(id -u)."
    exit 1
fi

if [[ ! -f "${SERVER_XML}" ]]; then
    err "No se encontró el archivo de configuración ${SERVER_XML}."
    exit 1
fi

mapfile -t active_domains < <(extract_active_domains)
if [[ "${#active_domains[@]}" -eq 0 ]]; then
    err "No se detectaron bloques <Host name=\"...\"> activos en ${SERVER_XML}."
    exit 1
fi

rm -f "${SSL_RUNTIME_DIR}"/*.p12

for domain in "${active_domains[@]}"; do
    pem_file="${CERTS_RO_DIR}/${domain}.pem"
    p12_file="${SSL_RUNTIME_DIR}/${domain}.p12"

    if [[ ! -f "${pem_file}" ]]; then
        err "Falta el archivo PEM requerido para el <Host> activo '${domain}': ${pem_file}"
        exit 1
    fi

    if [[ ! -s "${pem_file}" ]]; then
        err "El archivo PEM para '${domain}' está vacío: ${pem_file}"
        exit 1
    fi

    if ! openssl pkcs12 -export \
        -in "${pem_file}" \
        -inkey "${pem_file}" \
        -out "${p12_file}" \
        -name "${domain}" \
        -passout env:SSL_KEYSTORE_PASSWORD; then
        err "Falló la conversión openssl pkcs12 para el dominio '${domain}' (verifique clave privada y certificado en ${domain}.pem)."
        exit 1
    fi

    chmod 0600 "${p12_file}"

    if ! keytool -list \
        -keystore "${p12_file}" \
        -storetype PKCS12 \
        -storepass:env SSL_KEYSTORE_PASSWORD >/dev/null 2>&1; then
        err "Falló la validación con keytool (JDK 11) del keystore generado para '${domain}'."
        exit 1
    fi

    log "Keystore PKCS12 generado y validado en memoria (tmpfs) para: ${domain}"
done

shopt -s nullglob
all_pem_files=("${CERTS_RO_DIR}"/*.pem)
shopt -u nullglob

for pem_file in "${all_pem_files[@]}"; do
    pem_base="$(basename "${pem_file}")"
    pem_domain="${pem_base%.pem}"
    if ! printf '%s\n' "${active_domains[@]}" | grep -Fxq "${pem_domain}"; then
        warn "Certificado huérfano ignorado (sin <Host> activo en server.xml): ${pem_base}"
    fi
done

log "Todos los certificados TLS activos (${#active_domains[@]}) están listos. Iniciando Apache Tomcat 9..."
exec "$@"
