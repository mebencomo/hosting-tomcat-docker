# Plan 002: Soporte de Criptografía Post-Cuántica (PQC) sobre HTTPS Multidominio

- **Estado:** Aprobado
- **Intent origen:** `docs/sdlc/intents/intent-002-post-quantum-tls.md`
- **Spec origen:** `docs/sdlc/specs/spec-002-post-quantum-tls.md`
- **Workflow:** `.agent/workflows/03-build-and-test.md`
- **Convenciones aplicadas:** `.agent/rules/infra-conventions.md`

---

## 1. Archivos Versionados a Crear o Modificar

### Orquestación y Configuración de Apache Tomcat 9
1. **[MODIFICAR] `compose.yaml`** *(LF)*
   - Actualizar `services.tomcat.image` de `tomcat:9.0-jdk11-temurin-noble` a `tomcat:9.0-jdk11-temurin-resolute` (Ubuntu 26.04 LTS + OpenSSL 3.5 LTS + `libtcnative 1.3.x`), manteniendo intactos Tomcat 9.0 + Eclipse Temurin JDK 11, ejecución rootless (`${TOMCAT_UID}:${TOMCAT_GID}`), `TZ`, límites de recursos (`mem_limit`, `cpus`), `restart: unless-stopped`, `tmpfs` (`/run/tomcat-ssl`, `work`, `temp`) y aislamiento de `postgres:16-bookworm` en `backend_net` (`internal: true`).
2. **[MODIFICAR] `tomcat/conf/server.xml`** *(LF)*
   - Conservar `<Listener className="org.apache.catalina.core.AprLifecycleListener" SSLEngine="on" />`.
   - Añadir `<OpenSSLConf><OpenSSLConfCmd name="Groups" value="X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1" /></OpenSSLConf>` dentro de los cuatro bloques `<SSLHostConfig>` (`dominio1.com`, `*.dominio1.com`, `dominio2.com`, `*.dominio2.com`) del conector `8443`.
3. **[MODIFICAR] `tomcat/bin/docker-entrypoint.sh`** *(LF, `+x`)*
   - Extraer los `<Host name="...">` activos desde `/usr/local/tomcat/conf/server.xml` (eliminando comentarios XML `<!-- ... -->` con `awk`), generar y validar con `keytool` los keystores PKCS12 en `/run/tomcat-ssl/<dominio>.p12` únicamente para los `<Host>` activos e ignorar cualquier `.pem` huérfano con `[tomcat-entrypoint][WARN]`.
4. **[MODIFICAR] `run.sh`** *(LF, `+x`)*
   - Encapsular la validación `openssl pkcs12 -export` de `validate_pem_file` dentro de un subshell con `trap '[[ -n "${tmp_dir}" ]] && rm -rf "${tmp_dir}"' EXIT` registrado antes de `mktemp -d`.
   - Incorporar `warn()` en `validate_and_prepare()` para advertir sobre archivos `./certs/*.pem` huérfanos que no correspondan a ningún `<Host>` activo en `tomcat/conf/server.xml`, sin bloquear dominios válidos.

### Documentación y Trazabilidad SDLC
5. **[MODIFICAR] `README.md`** *(LF)*
   - Actualizar arquitectura y referencia de imagen a `tomcat:9.0-jdk11-temurin-resolute` (OpenSSL 3.5 LTS / PQC), ejemplo repetible de `<SSLHostConfig>` con `<OpenSSLConf>` para `dominio3.com`, y comandos de verificación PQC, fallback clásico, IP real anti-spoofing, certificados huérfanos y aislamiento de PostgreSQL 16.
6. **[CREAR] `docs/sdlc/plans/plan-002-post-quantum-tls.md`** *(LF)*
   - Registro del plan aprobado correspondiente a `spec-002-post-quantum-tls.md`.

---

## 2. Insumos Locales de Prueba (No Versionados)

- **`.env`**: Verificado localmente a partir de `.env.example` con credenciales ficticias seguras (protegido por `.gitignore`).
- **`certs/dominio1.com.pem` y `certs/dominio2.com.pem`**: Certificados autofirmados `.pem` combinados con `SAN` (`DNS:<dominio>,DNS:*.<dominio>`) generados con `./scripts/generate-dev-certs.sh`.

---

## 3. Plan de Validación Continua

1. **Verificación de OpenSSL 3.5 LTS y `libtcnative`:** Confirmar `OpenSSL 3.5.x` dentro del contenedor `tomcat` y logs de Catalina con `AprLifecycleListener` inicializando `https-openssl-nio-8443` sobre Tomcat 9 + JDK 11.
2. **Negociación PQC híbrida (`X25519MLKEM768` / `SecP256r1MLKEM768`) y SNI multidominio:** Validar handshake TLS 1.3 por defecto y explícito sobre `dominio1.com`, `www.dominio1.com` y `dominio2.com`.
3. **Compatibilidad hacia atrás (Fallback clásico):** Validar handshake TLS 1.3 clásico (`-groups X25519`) y TLS 1.2 (`-tls1_2`).
4. **Enrutamiento Virtual Host y aislamiento de contextos (`curl --resolve`):** Validar `200 OK` en `dominio1.com`, `www.dominio1.com`, `dominio2.com`, HTTP `:80`, `/app-prueba/` en `dominio1.com` y `404` en `dominio2.com/app-prueba/`.
5. **Preservación de IP real e inmunidad ante `X-Forwarded-For` falsificado:** Confirmar en `./logs/dominio1.com/access_log.*.log` que se registra la IP real del socket TCP y nunca `198.51.100.99`.
6. **Validación de `trap` y certificados `.pem` huérfanos:** Probar `./certs/huerfano.example.pem` con `./run.sh validate` y `./run.sh restart`, verificando advertencias `[run.sh][WARN]` y `[tomcat-entrypoint][WARN]`, ausencia de temporales `.validate.*` y ausencia de `huerfano.example.p12` en `/run/tomcat-ssl`.
7. **Aislamiento de PostgreSQL 16 e higiene Git:** Confirmar alcance TCP `tomcat -> postgres:5432`, no exposición de `:5432` al host y `git status` libre de secretos, certificados y logs, sin ejecutar `git push`.
