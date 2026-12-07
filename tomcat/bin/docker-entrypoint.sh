#!/usr/bin/env bash
set -euo pipefail

CERTS_RO_DIR="/usr/local/tomcat/certs-ro"
SSL_RUNTIME_DIR="/run/tomcat-ssl"

log() {
    printf '[tomcat-entrypoint] %s\n' "$*"
}

err() {
    printf '[tomcat-entrypoint][ERROR] %s\n' "$*" >&2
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

shopt -s nullglob
pem_files=("${CERTS_RO_DIR}"/*.pem)
shopt -u nullglob

if [[ "${#pem_files[@]}" -eq 0 ]]; then
    err "No se encontraron certificados *.pem en ${CERTS_RO_DIR}."
    exit 1
fi

rm -f "${SSL_RUNTIME_DIR}"/*.p12

for pem_file in "${pem_files[@]}"; do
    domain="$(basename "${pem_file}" .pem)"
    p12_file="${SSL_RUNTIME_DIR}/${domain}.p12"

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

log "Todos los certificados TLS (${#pem_files[@]}) están listos. Iniciando Apache Tomcat 9..."
exec "$@"
