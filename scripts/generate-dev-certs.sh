#!/usr/bin/env bash
set -euo pipefail
umask 077

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERTS_DIR="${PROJECT_ROOT}/certs"

mkdir -p "${CERTS_DIR}"

if [[ "$#" -gt 0 ]]; then
    domains=("$@")
else
    domains=("dominio1.com" "dominio2.com")
fi

tmp_dir="$(mktemp -d "${CERTS_DIR}/.tmp.XXXXXX")"
trap 'rm -rf "${tmp_dir}"' EXIT

for domain in "${domains[@]}"; do
    key_file="${tmp_dir}/${domain}.key"
    crt_file="${tmp_dir}/${domain}.crt"
    cfg_file="${tmp_dir}/${domain}.cnf"
    pem_file="${CERTS_DIR}/${domain}.pem"

    cat > "${cfg_file}" <<EOF
[req]
default_bits = 2048
prompt = no
default_md = sha256
distinguished_name = dn
x509_extensions = v3_req

[dn]
C = BO
O = Hosting Tomcat Dev
CN = ${domain}

[v3_req]
basicConstraints = CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:${domain},DNS:*.${domain}
EOF

    openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
        -keyout "${key_file}" \
        -out "${crt_file}" \
        -config "${cfg_file}" \
        -extensions v3_req >/dev/null

    # Formato combinado (.pem) idéntico a proveedores reales: clave privada + certificado
    cat "${key_file}" "${crt_file}" > "${pem_file}"
    chmod 0600 "${pem_file}"

    printf '[generate-dev-certs] Certificado combinado generado: %s (CN=%s, SAN=DNS:%s,DNS:*.%s)\n' \
        "${pem_file}" "${domain}" "${domain}" "${domain}"
done
