# Spec 002: Soporte de Criptografía Post-Cuántica (PQC) sobre HTTPS Multidominio

- **Estado:** Propuesto (pendiente de aprobación humana antes de `/03-build-and-test`)
- **Intent origen:** `docs/sdlc/intents/intent-002-post-quantum-tls.md`
- **Base arquitectónica previa:** `docs/sdlc/specs/spec-001-tomcat9-multidominio.md` (`v1.0.0`)
- **Convenciones aplicadas:** `.agent/rules/infra-conventions.md`

---

## 1. Diagnóstico Técnico del Entorno Actual (`v1.0.0`) y Empaquetado de OpenSSL en Tomcat 9

La inspección del entorno actualmente desplegado (`tomcat:9.0-jdk11-temurin-noble`) y de la matriz oficial de construcción de `docker-library/tomcat` explica exactamente por qué la versión `v1.0.0` no negocia intercambio de claves post-cuántico (`X25519MLKEM768` / ML-KEM) y cómo se resuelve sin cambiar de servidor web ni compilar imágenes propias:

1. **Cómo integra Tomcat 9 a OpenSSL en Windows frente a Linux/Docker:**
   - **Distribución Windows (`apache-tomcat-9.0.124-windows-x64.zip`):** Dado que Windows no incluye OpenSSL en el sistema operativo, Apache distribuye en `bin/` el binario precompilado `tcnative-1.dll` con **OpenSSL 3.5.x enlazado estáticamente**.
   - **Distribución Linux (`apache-tomcat-9.0.124.tar.gz` e imágenes oficiales Docker):** Apache **no** distribuye binarios `.so` ni empaqueta OpenSSL dentro del `.tar.gz`; únicamente incluye en `bin/` el código fuente C del puente JNI (`tomcat-native.tar.gz`, versión `1.3.10`).
   - Al construir cada imagen oficial, `docker-library/tomcat` instala `libssl-dev` y `libapr1-dev` desde los repositorios APT **de la distribución Linux base** (`FROM eclipse-temurin:11-jdk-<distro>`) y compila `libtcnative` enlazándolo dinámicamente contra `libssl.so.3` del sistema operativo contenedor.

2. **Por qué `tomcat:9.0-jdk11-temurin-noble` queda limitado a OpenSSL 3.0.13:**
   - En `v1.0.0`, `compose.yaml` fijó la variante `noble` (Ubuntu 24.04 LTS *Noble Numbat*), cuya rama de sistema congela **OpenSSL `3.0.13`** (`AprLifecycleListener` registra `Loaded Apache Tomcat Native library [1.3.10]` y `OpenSSL successfully initialized [OpenSSL 3.0.13 30 Jan 2024]`).
   - El soporte nativo de **ML-KEM (NIST FIPS 203)** y de los grupos híbridos TLS 1.3 (`X25519MLKEM768`, `SecP256r1MLKEM768`) se incorporó recién en **OpenSSL 3.5.0 LTS**.

3. **Disponibilidad inmediata en la variante oficial `tomcat:9.0-jdk11-temurin-resolute`:**
   - La matriz oficial vigente de `docker-library/tomcat` para Tomcat `9.0` + `jdk11` publica la variante **`tomcat:9.0-jdk11-temurin-resolute`** (de hecho, destino actual del alias `tomcat:9.0-jdk11` y `tomcat:9.0-jdk11-temurin`), construida sobre **Ubuntu 26.04 LTS (*Resolute Raccoon*)**.
   - Ubuntu 26.04 LTS incorpora **OpenSSL 3.5 LTS** como biblioteca criptográfica nativa del sistema (`libssl3t64`), por lo que `tomcat:9.0-jdk11-temurin-resolute` ya trae `libtcnative 1.3.10` compilado y enlazado oficialmente contra **OpenSSL 3.5.x** manteniendo intactos **Apache Tomcat 9.0.124** y **Eclipse Temurin JDK 11**.

4. **Independencia frente a `SunJSSE` de Java 11:**
   - Aunque `SunJSSE` en Java 11 carece de algoritmos KEM post-cuánticos, en la configuración actual de `server.xml` (`AprLifecycleListener SSLEngine="on"` + `Http11NioProtocol`), Tomcat levanta `https-openssl-nio-8443` (`OpenSSLImplementation` / `OpenSSLContext` / `OpenSSLEngine`).
   - En este modo híbrido JNI, **JDK 11 solo carga el certificado X.509 RSA/ECDSA y su clave privada desde el keystore PKCS12 en memoria**, mientras que **todo el handshake TLS 1.3 (`supported_groups`, `key_share` y derivación HKDF con `X25519MLKEM768`) lo ejecuta directamente OpenSSL 3.5 en código nativo C**.

---

## 2. Análisis Objetivo de Alternativas Arquitectónicas

Se evaluaron las cuatro alternativas técnicamente viables para habilitar intercambio de claves híbrido post-cuántico (`X25519MLKEM768`) manteniendo Tomcat 9 + Java 11:

| Criterio | A. Imagen oficial `tomcat:9.0-jdk11-temurin-resolute` (`libtcnative` + OpenSSL 3.5 LTS) — **ELEGIDA** | B. Compilación manual (`Dockerfile` sobre `noble` compilando OpenSSL 3.5 + `tcnative`) | C. Tomcat 9 + Bouncy Castle JSSE (`bcprov` + `bctls-jdk18on` en JDK 11) | D. Terminador TLS inverso dedicado delante de Tomcat (`haproxy:3.2-alpine` / `nginx` / `caddy`) |
| :--- | :--- | :--- | :--- | :--- |
| **Soporte PQC real en imagen oficial vigente (sin `docker build`)** | **Sí.** Imagen oficial Docker sobre Ubuntu 26.04 LTS con **OpenSSL 3.5 LTS** y `libtcnative` precompilado por `docker-library/tomcat`. | **No.** Requiere mantener un `Dockerfile` propio y compilar C desde código fuente, rompiendo el flujo sin `docker build`. | **No en imagen base.** Requiere inyectar JARs externos (`bcprov`/`bctls`) en el `CLASSPATH` de arranque de la JVM y alterar `java.security`. | **Sí.** Imágenes oficiales sobre Alpine con OpenSSL 3.5 LTS (HAProxy/Nginx) o Go 1.24+ (Caddy). |
| **Complejidad topológica y de red** | **Mínima (2 contenedores):** Conserva intacta la arquitectura `v1.0.0` (`tomcat` + `postgres`), sin contenedores ni subredes adicionales. | **Baja en red, alta en build:** 2 contenedores, pero acoplamiento frágil de ABI con `libssl.so.3` del sistema base. | **Alto riesgo colateral:** Reemplazar `SunJSSE` globalmente afecta conexiones TLS salientes de las webapps y choca con `.war` que empaqueten versiones antiguas de `bcprov`. | **Mayor (3 contenedores y 3 redes):** Añade un contenedor de borde, subred dedicada `proxy_net`, saneamiento `X-Forwarded-*` y configuración estricta de `RemoteIpValve`. |
| **Preservación de IP real del cliente y protección anti-spoofing** | **Nativa por socket TCP:** Tomcat recibe la conexión directa; `request.getRemoteAddr()` y `%h` en `AccessLogValve` leen la IP real del socket e ignoran cualquier cabecera `X-Forwarded-For` externa. | **Nativa por socket TCP** (igual que A). | **Nativa por socket TCP** (igual que A). | **Indirecta:** Depende de `X-Forwarded-For` inyectado por el proxy y de restringir `internalProxies` en `RemoteIpValve` para no descartar clientes LAN RFC 1918. |
| **Continuidad de `./certs/<dominio>.pem` y operación con `./run.sh`** | **Continuidad total con `v1.0.0`:** Conserva conversión `.pem -> .p12` en `tmpfs` (`/run/tomcat-ssl`), `.env`, `server.xml` y subcomandos actuales de `run.sh`. | Igual que A, pero exige reconstruir la imagen ante cada actualización. | Exige desactivar `AprLifecycleListener` y ajustar `setenv.sh` / keystores. | Elimina `<SSLHostConfig>` y `.p12`, pero obliga a sincronizar u orquestar certificados/configuración en un tercer servicio. |
| **Mantenimiento de parches de seguridad** | **Muy bajo (doble LTS):** `docker compose pull` sobre `tomcat:9.0-jdk11-temurin-resolute` (Ubuntu 26.04 LTS hasta 2031 + OpenSSL 3.5 LTS hasta 2030). | **Muy alto:** Recompilación manual urgente ante cada CVE de OpenSSL o Tomcat. | **Medio-Alto:** Seguimiento manual de artefactos Maven fuera de Docker Hub. | **Bajo, pero con un servicio adicional** que monitorear y actualizar. |

---

## 3. Recomendación Justificada y Arquitectura Elegida

### 3.1. Por qué se elige la Alternativa A (`tomcat:9.0-jdk11-temurin-resolute` con OpenSSL 3.5 LTS)

1. **Cambio quirúrgico, 100% oficial y cero `docker build`:** Actualizar la etiqueta base de `tomcat:9.0-jdk11-temurin-noble` a **`tomcat:9.0-jdk11-temurin-resolute`** conserva exactamente el mismo runtime de aplicaciones (`Apache Tomcat 9.0.124` + `Eclipse Temurin JDK 11`) mientras actualiza la capa nativa `libtcnative` a **OpenSSL 3.5 LTS** mantenida oficialmente por Canonical y Docker Official Images.
2. **Cero sobrecarga operativa ni piezas nuevas:** Se mantiene la topología limpia de **2 contenedores** (`tomcat` + `postgres`) validada en `spec-001`. No se introducen proxies intermedios, subredes IPAM estáticas ni `RemoteIpValve`: la IP real del cliente (tanto pública como de redes LAN privadas) llega directamente por el socket TCP a Tomcat, siendo inmune por diseño a cualquier intento de falsificación de `X-Forwarded-For`.
3. **Negociación PQC híbrida determinista con fallback clásico transparente:**
   - OpenSSL 3.5 prioriza `X25519MLKEM768` de serie en TLS 1.3.
   - Adicionalmente, mediante el elemento nativo `<OpenSSLConf>` (`SSL_CONF_cmd` de OpenSSL) dentro de cada `<SSLHostConfig>` en `tomcat/conf/server.xml`, se fija de forma explícita y auditable la lista ordenada de grupos:
     ```text
     X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1
     ```
   - Así, clientes modernos negocian **`X25519MLKEM768`** (o `SecP256r1MLKEM768`), clientes TLS 1.3 clásicos sin soporte ML-KEM negocian `X25519` / `secp256r1` / `secp384r1`, y clientes legados TLS 1.2 negocian ECDHE clásico sin errores de handshake.

### 3.2. Diagrama de Arquitectura (`v1.1.0` — PQC Nativo en Tomcat 9)

```text
Internet / LAN (HTTP :80 / HTTPS :443 TLS 1.3 PQC X25519MLKEM768 + SNI)
                                │
                                ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ Host                                                                    │
│  ├─ ./run.sh  ──►  docker compose (compose.yaml + .env)                 │
│  ├─ ./certs/<dominio>.pem (:ro, clave + hoja + cadena)                  │
│  ├─ ./tomcat/bin/docker-entrypoint.sh (:ro)                             │
│  ├─ ./tomcat/conf/{server.xml, logging.properties, context.xml} (:ro)   │
│  ├─ ./webapps/<dominio>/{ROOT, app-prueba, *.war}                       │
│  └─ ./logs/<dominio>/{access_log.*, host-app.*} (IP real socket TCP)    │
└───────────────────────────────┬─────────────────────────────────────────┘
                                │ Puertos publicados: 80->8080, 443->8443
                                ▼ (frontend_net)
                ┌───────────────────────────────────────┐
                │ Container: tomcat                     │
                │ tomcat:9.0-jdk11-temurin-resolute     │
                │ - Ubuntu 26.04 LTS + OpenSSL 3.5 LTS  │
                │ - libtcnative 1.3.x (https-openssl)   │
                │ - OpenSSLConf Groups: X25519MLKEM768  │
                │ - UID:GID del host (rootless)         │
                │ - tmpfs: /run/tomcat-ssl (.pem->.p12) │
                └───────────────────┬───────────────────┘
                                    │ Red interna aislada: backend_net (internal: true)
                                    │ TCP :5432 (inalcanzable desde el host)
                                    ▼
                ┌───────────────────────────────────────┐
                │ Container: postgres                   │
                │ postgres:16-bookworm                  │
                │ - Volumen: postgres_data              │
                │ - Sin puertos publicados              │
                └───────────────────────────────────────┘
```

### 3.3. Coordinación entre `run.sh` y `docker-entrypoint.sh` para Certificados Huérfanos y Limpieza con `trap`

Para cumplir de extremo a extremo con las dos mejoras de auditoría de `spec-001` incluidas en `intent-002`:
1. **Limpieza garantizada con `trap` en `validate_pem_file` (`run.sh`):**
   - La validación criptográfica `openssl pkcs12 -export` sobre el directorio temporal `.validate.XXXXXX` se encapsula en un **subshell `( ... )`** que registra `trap '[[ -n "${tmp_dir}" ]] && rm -rf "${tmp_dir}"' EXIT` **antes** de invocar `mktemp -d`.
   - De este modo, cualquier retorno normal, fallo de validación o señal (`SIGINT`, `SIGTERM`) elimina el directorio temporal sin interferir con traps globales del proceso principal.
2. **Manejo seguro y consistente de certificados `./certs/*.pem` huérfanos (`run.sh` + `tomcat/bin/docker-entrypoint.sh`):**
   - En `v1.0.0`, `tomcat/bin/docker-entrypoint.sh` iteraba sobre todos los archivos `*.pem` de `/usr/local/tomcat/certs-ro` sin consultar `server.xml`. Si un operador dejaba en `./certs/` un `.pem` huérfano (no asociado a ningún `<Host>` activo, o incluso incompleto/antiguo), `docker-entrypoint.sh` intentaba convertirlo a `.p12` en memoria y podía abortar el arranque de todo Tomcat.
   - Con el nuevo diseño coordinado:
     - `run.sh` valida obligatoriamente los `.pem` de los `<Host>` activos en `tomcat/conf/server.xml` y emite una advertencia explícita `[run.sh][WARN]` por cada `./certs/*.pem` adicional que no corresponda a ningún `<Host>` activo, terminando con código `0` si los dominios activos son válidos.
     - `tomcat/bin/docker-entrypoint.sh` extrae también la lista de `<Host name="...">` activos desde `/usr/local/tomcat/conf/server.xml` (ignorando comentarios XML), convierte a `/run/tomcat-ssl/<dominio>.p12` **únicamente** los certificados de los `<Host>` activos y emite `[tomcat-entrypoint][WARN]` ignorando cualquier `.pem` huérfano (incluso ante reinicios automáticos del contenedor tras un corte eléctrico).

---

## 4. Impacto Exacto en los Archivos del Repositorio

### 4.1. Resumen de Cambios

| Archivo | Acción | Propósito del cambio |
| :--- | :--- | :--- |
| `compose.yaml` | **MODIFICAR** *(LF)* | Actualizar `image:` del servicio `tomcat` de `tomcat:9.0-jdk11-temurin-noble` a `tomcat:9.0-jdk11-temurin-resolute` (Ubuntu 26.04 LTS + OpenSSL 3.5 LTS). |
| `tomcat/conf/server.xml` | **MODIFICAR** *(LF)* | Añadir `<OpenSSLConf><OpenSSLConfCmd name="Groups" value="X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1" /></OpenSSLConf>` en cada `<SSLHostConfig>` para fijar explícitamente prioridad PQC híbrida + fallback clásico. |
| `tomcat/bin/docker-entrypoint.sh` | **MODIFICAR** *(LF, `+x`)* | Leer los `<Host>` activos de `/usr/local/tomcat/conf/server.xml` (sin comentarios XML), generar `.p12` en `/run/tomcat-ssl` solo para dominios activos e ignorar `.pem` huérfanos con `[tomcat-entrypoint][WARN]`. |
| `run.sh` | **MODIFICAR** *(LF, `+x`)* | Encapsular `mktemp` en `validate_pem_file` dentro de un subshell con `trap ... EXIT`, e incorporar `warn()` en `validate_and_prepare` para advertir sobre `./certs/*.pem` huérfanos sin interrumpir dominios válidos. |
| `README.md` | **MODIFICAR** | Actualizar referencia de imagen a `tomcat:9.0-jdk11-temurin-resolute` (OpenSSL 3.5 LTS / PQC), ejemplo de `<SSLHostConfig>` con `<OpenSSLConf>` para `dominio3.com` y comandos de prueba PQC, fallback clásico e IP real. |

*(Sin archivos nuevos ni eliminados. Permanecen sin cambios: `.env.example`, `.gitattributes`, `.gitignore`, `tomcat/conf/logging.properties`, `tomcat/conf/context.xml`, `scripts/generate-dev-certs.sh` y `webapps/*`).*

---

### 4.2. Especificación Detallada de Archivos Modificados

#### A. `compose.yaml` (Modificado)
Cambio exclusivo de la imagen base del servicio `tomcat` (línea 25), conservando intactos volúmenes, `tmpfs`, `ports`, variables de entorno, usuario rootless, redes (`frontend_net`, `backend_net`) y `healthcheck`:
```yaml
  tomcat:
    image: tomcat:9.0-jdk11-temurin-resolute
```

#### B. `tomcat/conf/server.xml` (Modificado)
Se conserva `<Listener className="org.apache.catalina.core.AprLifecycleListener" SSLEngine="on" />` y se añade `<OpenSSLConf>` con el comando `Groups` de `SSL_CONF_cmd(3)` en los cuatro bloques `<SSLHostConfig>`:
```xml
        <!-- Conector HTTPS NIO + OpenSSL 3.5 (PQC X25519MLKEM768 + fallback clásico + SNI) -->
        <Connector port="8443"
                   protocol="org.apache.coyote.http11.Http11NioProtocol"
                   maxThreads="200"
                   SSLEnabled="true"
                   scheme="https"
                   secure="true"
                   maxParameterCount="1000"
                   defaultSSLHostConfigName="dominio1.com">

            <!-- Dominio 1: raíz (apex) y subdominios (incluye www.dominio1.com) -->
            <SSLHostConfig hostName="dominio1.com" protocols="TLSv1.2+TLSv1.3">
                <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio1.com.p12"
                             certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                             certificateKeystoreType="PKCS12" />
                <OpenSSLConf>
                    <OpenSSLConfCmd name="Groups"
                                    value="X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1" />
                </OpenSSLConf>
            </SSLHostConfig>
            <SSLHostConfig hostName="*.dominio1.com" protocols="TLSv1.2+TLSv1.3">
                <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio1.com.p12"
                             certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                             certificateKeystoreType="PKCS12" />
                <OpenSSLConf>
                    <OpenSSLConfCmd name="Groups"
                                    value="X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1" />
                </OpenSSLConf>
            </SSLHostConfig>

            <!-- Dominio 2: raíz (apex) y subdominios (incluye www.dominio2.com) -->
            <SSLHostConfig hostName="dominio2.com" protocols="TLSv1.2+TLSv1.3">
                <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio2.com.p12"
                             certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                             certificateKeystoreType="PKCS12" />
                <OpenSSLConf>
                    <OpenSSLConfCmd name="Groups"
                                    value="X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1" />
                </OpenSSLConf>
            </SSLHostConfig>
            <SSLHostConfig hostName="*.dominio2.com" protocols="TLSv1.2+TLSv1.3">
                <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio2.com.p12"
                             certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                             certificateKeystoreType="PKCS12" />
                <OpenSSLConf>
                    <OpenSSLConfCmd name="Groups"
                                    value="X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1" />
                </OpenSSLConf>
            </SSLHostConfig>
        </Connector>
```

#### C. `tomcat/bin/docker-entrypoint.sh` (Modificado — LF, `+x`)
Responsabilidades actualizadas al iniciar el contenedor:
1. Definir `SERVER_XML="/usr/local/tomcat/conf/server.xml"` y función `warn() { printf '[tomcat-entrypoint][WARN] %s\n' "$*" >&2; }`.
2. Extraer los nombres de `<Host name="...">` activos eliminando previamente comentarios XML `<!-- ... -->` con `awk` (misma lógica probada en `run.sh`), abortando con error explícito si `server.xml` no existe o no declara ningún `<Host>` activo.
3. Limpiar `${SSL_RUNTIME_DIR}/*.p12` y recorrer **exclusivamente** los dominios activos (`active_domains[]`):
   - Verificar que exista y no esté vacío `${CERTS_RO_DIR}/${domain}.pem`.
   - Exportar `${SSL_RUNTIME_DIR}/${domain}.p12` (`chmod 0600`) con `openssl pkcs12 -export ... -passout env:SSL_KEYSTORE_PASSWORD` y validarlo con `keytool -list ... -storepass:env SSL_KEYSTORE_PASSWORD`.
4. Recorrer `"${CERTS_RO_DIR}"/*.pem` (`nullglob`) y, para cualquier `.pem` cuyo nombre base no figure en `active_domains[]`, emitir:
   ```text
   [tomcat-entrypoint][WARN] Certificado huérfano ignorado (sin <Host> activo en server.xml): <archivo>.pem
   ```
   sin convertirlo a `.p12` ni detener el arranque.

#### D. `run.sh` (Modificado — incluye los 2 hallazgos bajos de auditoría de `spec-001`)
1. **Hallazgo bajo #1 (`trap` en `validate_pem_file`):**
   Reemplazar la creación y borrado manual de `tmp_dir` por un subshell con `trap ... EXIT` registrado antes de `mktemp -d`:
   ```bash
   if ! (
       tmp_dir=""
       trap '[[ -n "${tmp_dir}" ]] && rm -rf "${tmp_dir}"' EXIT
       tmp_dir="$(umask 077 && mktemp -d "${CERTS_DIR}/.validate.XXXXXX")"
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
   ```
2. **Hallazgo bajo #2 (Advertencia explícita por `.pem` huérfanos en `./certs/`):**
   - Incorporar `warn() { printf '[run.sh][WARN] %s\n' "$*" >&2; }`.
   - En `validate_and_prepare()`, tras validar que todos los `<Host>` activos tengan sus `<SSLHostConfig>` y su `./certs/<dominio>.pem` válido, inspeccionar `"${CERTS_DIR}"/*.pem` (`nullglob`) y por cada archivo cuyo nombre base no esté en `domains[]` emitir:
     ```text
     [run.sh][WARN] Certificado huérfano detectado: ./certs/<archivo>.pem no corresponde a ningún <Host> activo en tomcat/conf/server.xml (será ignorado).
     ```

---

## 5. Procedimiento Repetible para Agregar un Nuevo Dominio (`dominio3.com`)

El flujo operativo de `v1.0.0` se mantiene intacto, incorporando únicamente `<OpenSSLConf>` en los bloques `<SSLHostConfig>` del nuevo dominio:

1. **Certificado TLS combinado:** Copiar `./certs/dominio3.com.pem` (clave privada + certificado hoja + cadena intermedia).
2. **Aplicaciones web:** Crear `./webapps/dominio3.com/ROOT/` (o copiar `ROOT.war`).
3. **`tomcat/conf/server.xml`:**
   - Añadir los dos bloques `<SSLHostConfig>` (`dominio3.com` y `*.dominio3.com`) con el subelemento `<OpenSSLConf>` (`Groups` con `X25519MLKEM768:SecP256r1MLKEM768:X25519:secp256r1:secp384r1`).
   - Añadir el bloque `<Host name="dominio3.com" appBase="webapps/dominio3.com">` con `<Alias>www.dominio3.com</Alias>` y su `AccessLogValve`.
4. **`tomcat/conf/logging.properties`:** Añadir el `AsyncFileHandler` dedicado para `dominio3.com`.
5. **Aplicar sin `docker build`:** Ejecutar `./run.sh restart` (también aplicable para renovar cualquier `./certs/<dominio>.pem`).

---

## 6. Plan de Validación y Comandos de Prueba

Todos los comandos siguientes deben ejecutarse y evidenciarse durante `/03-build-and-test`:

### 6.1. Verificación de OpenSSL 3.5 LTS y `libtcnative` en el Contenedor Oficial de Tomcat
```bash
# 1) Versión de OpenSSL del sistema dentro de tomcat:9.0-jdk11-temurin-resolute (debe ser OpenSSL 3.5.x)
docker compose exec tomcat openssl version

# 2) Confirmación en logs de Catalina: Tomcat 9.0.x + JDK 11 + libtcnative inicializando OpenSSL 3.5.x en https-openssl-nio-8443
docker compose logs tomcat | grep -E "Server version name|JVM Version|Loaded Apache Tomcat Native|OpenSSL successfully initialized|https-openssl-nio-8443"
```

### 6.2. Verificación de Negociación PQC Híbrida (`X25519MLKEM768`) y SNI Multidominio (`openssl` 3.5+)
```bash
# 1) Negociación por defecto (sin forzar -groups): debe elegir TLSv1.3 + X25519MLKEM768 en dominio1.com
openssl s_client -connect 127.0.0.1:443 -servername dominio1.com </dev/null 2>&1 \
  | grep -E "Protocol|Cipher|Negotiated TLS1.3 group|Peer Temp Key|Server Temp Key|subject="

# 2) Negociación PQC explícita para dominio1.com, alias www.dominio1.com y dominio2.com (verificando CN/SAN independientes por SNI)
for host in dominio1.com www.dominio1.com dominio2.com; do
  echo "=== SNI: ${host} ==="
  openssl s_client -connect 127.0.0.1:443 -servername "${host}" -groups X25519MLKEM768 </dev/null 2>/dev/null \
    | awk '/Negotiated TLS1.3 group/ || /BEGIN CERTIFICATE/,/END CERTIFICATE/' \
    | tee >(grep "Negotiated TLS1.3 group" >&2) \
    | openssl x509 -noout -subject -ext subjectAltName
done

# 3) Grupo híbrido NIST alternativo (SecP256r1MLKEM768)
openssl s_client -connect 127.0.0.1:443 -servername dominio1.com -groups SecP256r1MLKEM768 </dev/null 2>&1 \
  | grep "Negotiated TLS1.3 group"
```
*Resultado esperado:* `Negotiated TLS1.3 group: X25519MLKEM768` (casos 1 y 2) y `Negotiated TLS1.3 group: SecP256r1MLKEM768` (caso 3), presentando el certificado específico de cada dominio.

### 6.3. Verificación de Compatibilidad Hacia Atrás (Fallback Clásico TLS 1.3 y TLS 1.2)
```bash
# Fallback clásico en TLS 1.3 (cliente sin soporte ML-KEM que solo anuncia X25519)
openssl s_client -connect 127.0.0.1:443 -servername dominio1.com -groups X25519 </dev/null 2>&1 \
  | grep -E "Protocol|Negotiated TLS1.3 group"

# Fallback clásico en TLS 1.2 (cliente legado TLS 1.2 ECDHE)
openssl s_client -connect 127.0.0.1:443 -servername dominio1.com -tls1_2 </dev/null 2>&1 \
  | grep -E "New, TLSv1.2|Protocol|Server Temp Key"
```
*Resultado esperado:* `Negotiated TLS1.3 group: X25519` en TLS 1.3 clásico y handshake exitoso `TLSv1.2` con clave efímera ECDH en TLS 1.2.

### 6.4. Verificación Funcional HTTPS/HTTP y Aislamiento de Contextos (`curl --resolve`)
> Nota: En hosts Windows donde `curl` enlaza contra `Schannel`, `curl` valida interoperabilidad real con la pila TLS del SO sin pasar `--curves`; en hosts Linux con `curl` + OpenSSL 3.5+, se puede añadir opcionalmente `--curves X25519MLKEM768`.

```bash
# ROOT de dominio1.com (HTTPS y alias www) y dominio2.com
curl --noproxy '*' -kfsS --resolve dominio1.com:443:127.0.0.1 https://dominio1.com/
curl --noproxy '*' -kfsS --resolve www.dominio1.com:443:127.0.0.1 https://www.dominio1.com/
curl --noproxy '*' -kfsS --resolve dominio2.com:443:127.0.0.1 https://dominio2.com/

# Aislamiento de contextos: /app-prueba/ devuelve 200 en dominio1.com y 404 en dominio2.com
curl --noproxy '*' -kfsS --resolve dominio1.com:443:127.0.0.1 https://dominio1.com/app-prueba/
curl --noproxy '*' -ks -o /dev/null -w "%{http_code}\n" --resolve dominio2.com:443:127.0.0.1 https://dominio2.com/app-prueba/

# Compatibilidad HTTP en puerto :80
curl --noproxy '*' -fsS --resolve dominio1.com:80:127.0.0.1 http://dominio1.com/
```

### 6.5. Verificación de IP Real del Cliente e Inmunidad ante `X-Forwarded-For` Falsificado
```bash
# Enviar una cabecera X-Forwarded-For falsificada desde el cliente externo
curl --noproxy '*' -kfsS \
  -H "X-Forwarded-For: 198.51.100.99" \
  --resolve dominio1.com:443:127.0.0.1 \
  https://dominio1.com/ >/dev/null

# Revisar las últimas líneas del access_log de dominio1.com:
# Debe figurar la IP real del socket TCP del cliente (NUNCA la IP falsificada 198.51.100.99)
tail -n 5 ./logs/dominio1.com/access_log.*.log ./logs/dominio1.com/host-app.*.log
```

### 6.6. Verificación de Mejoras de Auditoría en `run.sh` y `docker-entrypoint.sh` (`trap` y `.pem` Huérfanos)
```bash
# 1) Crear un archivo .pem huérfano no declarado en server.xml (incluso con contenido inválido)
printf 'CERTIFICADO_HUERFANO_NO_DECLARADO\n' > ./certs/huerfano.example.pem

# 2) Ejecutar ./run.sh validate: debe emitir [run.sh][WARN] por huerfano.example.pem, terminar con código 0 y no dejar carpetas .validate.* en ./certs/
./run.sh validate
ls -la ./certs/

# 3) Reiniciar Tomcat: debe arrancar sano, emitir [tomcat-entrypoint][WARN] e ignorar huerfano.example.pem sin crear huerfano.example.p12 en /run/tomcat-ssl
./run.sh restart
docker compose logs tomcat | grep "huerfano.example.pem"
docker compose exec tomcat ls -la /run/tomcat-ssl

# 4) Limpiar archivo huérfano de prueba
rm -f ./certs/huerfano.example.pem
```

### 6.7. Verificación de Aislamiento de Red de PostgreSQL 16
```bash
# 1) Tomcat alcanza a PostgreSQL en backend_net (:5432)
docker compose exec tomcat bash -c 'cat < /dev/null > /dev/tcp/postgres/5432 && echo "OK: Tomcat -> PostgreSQL 5432"'

# 2) PostgreSQL (:5432) no publica puertos directos en el host
docker compose port postgres 5432 || echo "OK: 5432 no expuesto al host"
```
