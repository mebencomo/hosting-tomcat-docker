# Plan 001: Hosting Multidominio con Tomcat 9 (Java 11) y PostgreSQL en Docker

- **Estado:** Aprobado
- **Spec origen:** `docs/sdlc/specs/spec-001-tomcat9-multidominio.md`
- **Workflow:** `.agent/workflows/03-build-and-test.md`
- **Convenciones aplicadas:** `.agent/rules/infra-conventions.md`

---

## 1. Archivos Versionados a Crear o Modificar

### Control de Git y Variables de Entorno
1. **[MODIFICAR] `.gitignore`**
   - Bloquear globalmente `*.pem`, `*.key`, `*.p12`, `.env` y `.env.*` (con excepción `!.env.example`).
   - Ignorar `logs/*` (`!logs/.gitkeep`), `webapps/*/*.war` y `tomcat/conf/Catalina/`.
2. **[CREAR] `.gitattributes`**
   - Forzar `eol=lf` para `*.sh`, `*.xml`, `*.properties`, `*.yaml` y `*.jsp` de modo que los contenedores Linux nunca reciban `\r` incluso con `core.autocrlf=true`.
3. **[CREAR] `.env.example`**
   - Plantilla documentada sin secretos reales con: `TZ`, `TOMCAT_UID`, `TOMCAT_GID`, `TOMCAT_HTTP_PORT`, `TOMCAT_HTTPS_PORT`, `TOMCAT_MEM_LIMIT`, `TOMCAT_CPUS`, `TOMCAT_JAVA_OPTS`, `SSL_KEYSTORE_PASSWORD`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_MEM_LIMIT`, `POSTGRES_CPUS`.

### Orquestación y Operación
4. **[CREAR] `compose.yaml`**
   - Sintaxis moderna de Docker Compose (sin el campo obsoleto `version:`).
   - **Servicio `postgres` (`postgres:16-bookworm`):**
     - Conectado únicamente a la red `backend_net` (`internal: true`), sin sección `ports:`.
     - Volumen persistente `postgres_data:/var/lib/postgresql/data`.
     - Variables `TZ`, `PGTZ`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD`.
     - `restart: unless-stopped`, `mem_limit: ${POSTGRES_MEM_LIMIT:-512m}`, `cpus: ${POSTGRES_CPUS:-1.0}` y `healthcheck` con `pg_isready`.
   - **Servicio `tomcat` (`tomcat:9.0-jdk11-temurin-noble`):**
     - Conectado a `frontend_net` (bridge para publicar `"${TOMCAT_HTTP_PORT:-80}:8080"` y `"${TOMCAT_HTTPS_PORT:-443}:8443"`) y a `backend_net` (`internal: true`, acceso interno a `postgres:5432`).
     - `depends_on: postgres: condition: service_healthy`.
     - Ejecución no-root `user: "${TOMCAT_UID:-1000}:${TOMCAT_GID:-1000}"`.
     - `TZ=${TZ}` y `CATALINA_OPTS` con `-Duser.timezone=${TZ}`, `-Djava.security.egd=file:/dev/./urandom`, `-Dorg.apache.tomcat.util.digester.PROPERTY_SOURCE=org.apache.tomcat.util.digester.EnvironmentPropertySource` y `${TOMCAT_JAVA_OPTS}`.
     - `restart: unless-stopped`, `mem_limit: ${TOMCAT_MEM_LIMIT:-1g}`, `cpus: ${TOMCAT_CPUS:-1.5}` y `healthcheck` local sobre `:8080`/`:8443`.
     - Bind mounts individuales de archivos en `conf/` (`server.xml`, `logging.properties`, `context.xml` en `:ro` + carpeta `Catalina/` en `rw`) para preservar `web.xml` y `catalina.properties` nativos de la imagen oficial, junto con `./certs:/usr/local/tomcat/certs-ro:ro`, `./webapps:/usr/local/tomcat/webapps`, `./logs:/usr/local/tomcat/logs` y `docker-entrypoint.sh`.
     - Montajes `tmpfs` en memoria para `/run/tomcat-ssl` (`mode=0700`), `/usr/local/tomcat/work` y `/usr/local/tomcat/temp` con `uid`/`gid` del usuario de Tomcat.
5. **[CREAR] `run.sh`** *(LF)*
   - CLI operativa con subcomandos: `up` (por defecto), `down`, `restart`, `logs`, `status`, `validate`.
   - Verifica precondiciones (`.env` existente, presencia de certificados `./certs/<dominio>.pem` según los `<Host>` definidos en `tomcat/conf/server.xml`), resuelve `TOMCAT_UID`/`TOMCAT_GID` y pre-crea `./logs/<dominio>`, `./webapps/<dominio>` y `./tomcat/conf/Catalina/<dominio>` antes de invocar `docker compose`.
6. **[CREAR] `scripts/generate-dev-certs.sh`** *(LF)*
   - Genera certificados autofirmados `.pem` combinados (clave privada + certificado hoja con `subjectAltName = DNS:<dominio>,DNS:*.<dominio>`) para `dominio1.com` y `dominio2.com` (o dominios pasados por argumento) en `./certs/`.

### Configuración de Apache Tomcat 9
7. **[CREAR] `tomcat/bin/docker-entrypoint.sh`** *(LF)*
   - Itera sobre `/usr/local/tomcat/certs-ro/*.pem`, convierte cada uno en memoria a `/run/tomcat-ssl/<dominio>.p12` mediante `openssl pkcs12 -export` usando `${SSL_KEYSTORE_PASSWORD}`, valida cada keystore con `keytool -list -storetype PKCS12` (abortando con mensaje explícito si algún certificado es inválido o carece de clave privada) y ejecuta `exec "$@"`.
8. **[CREAR] `tomcat/conf/server.xml`**
   - Conector HTTP en `8080` (`redirectPort="8443"`).
   - Conector HTTPS NIO en `8443` (`SSLEnabled="true"`, `defaultSSLHostConfigName="dominio1.com"`) con doble `<SSLHostConfig>` por dominio (`dominio1.com` + `*.dominio1.com`, `dominio2.com` + `*.dominio2.com`) apuntando a `/run/tomcat-ssl/<dominio>.p12` con `TLSv1.2+TLSv1.3` y `${SSL_KEYSTORE_PASSWORD}`.
   - `<Engine name="Catalina" defaultHost="dominio1.com">` con `<Host>` para `dominio1.com` (alias `www.dominio1.com`, `appBase="webapps/dominio1.com"`) y `dominio2.com` (alias `www.dominio2.com`, `appBase="webapps/dominio2.com"`), cada uno con su `AccessLogValve` dedicada en `logs/<dominio>`.
9. **[CREAR] `tomcat/conf/context.xml`**
   - `<Context swallowOutput="true">` para redirigir `System.out`/`System.err` de cada webapp durante peticiones HTTP al logger del Virtual Host correspondiente.
10. **[CREAR] `tomcat/conf/logging.properties`**
    - Configuración JULI con `AsyncFileHandler` independientes para `Catalina`, `localhost`, `dominio1.com` (`${catalina.base}/logs/dominio1.com/host-app.*`) y `dominio2.com` (`${catalina.base}/logs/dominio2.com/host-app.*`), con `useParentHandlers = false` por `<Host>`.

### Estructura de Directorios, Webapps Base y Documentación
11. **[CREAR] `certs/.gitkeep` y `logs/.gitkeep`**
    - Mantienen la estructura de directorios en Git sin versionar certificados ni logs.
12. **[CREAR] `webapps/dominio1.com/ROOT/index.jsp`**
    - Página raíz de `dominio1.com` que identifica el host recibido y registra una línea de prueba para validar `host-app.*.log`.
13. **[CREAR] `webapps/dominio1.com/app-prueba/index.jsp`**
    - Webapp secundaria exclusiva de `dominio1.com` (`/app-prueba/`) para validar aislamiento de contextos entre dominios (HTTP `200` en `dominio1.com`, `404` en `dominio2.com`).
14. **[CREAR] `webapps/dominio2.com/ROOT/index.jsp`**
    - Página raíz independiente de `dominio2.com`.
15. **[CREAR] `README.md`**
    - Guía completa de operación (`./run.sh`), arquitectura, alta repetible de nuevos dominios (`dominio3.com`), renovación de certificados `.pem` en caliente y todos los comandos de verificación (`openssl s_client`, `curl --resolve`, revisión de logs y prueba de red hacia PostgreSQL).

---

## 2. Insumos Locales de Prueba (No Versionados)

- **`.env`**: Creado localmente a partir de `.env.example` con credenciales ficticias seguras para el entorno de validación.
- **`certs/dominio1.com.pem` y `certs/dominio2.com.pem`**: Generados mediante `./scripts/generate-dev-certs.sh`.

---

## 3. Plan de Validación Continua

1. **Arranque limpio y conversión `.pem` -> `.p12` en `tmpfs`:** Ejecución de `./run.sh up` y `./run.sh status`, verificando que `/run/tomcat-ssl/*.p12` exista solo en memoria y que ningún `.p12` aparezca en `./certs/`.
2. **Validación TLS SNI (`openssl s_client`):** Comprobación de `subject` y `subjectAltName` para `dominio1.com`, `www.dominio1.com` y `dominio2.com` en `127.0.0.1:443`.
3. **Validación de Virtual Hosts y aislamiento de contextos (`curl --resolve`):**
   - `200 OK` con contenido de `dominio1.com` en `https://dominio1.com/` y `https://www.dominio1.com/`.
   - `200 OK` con contenido independiente en `https://dominio2.com/`.
   - `200 OK` en `https://dominio1.com/app-prueba/` y `404` en `https://dominio2.com/app-prueba/`.
4. **Validación de logs separados en el host y recarga sin `docker build`:**
   - Inspección directa en el host de `./logs/dominio1.com/{access_log.*,host-app.*}` y `./logs/dominio2.com/{access_log.*,host-app.*}`.
   - Prueba de edición en `tomcat/conf/server.xml` + `./run.sh restart` verificando que aplica sin `docker build`.
5. **Validación de red interna y aislamiento de PostgreSQL:**
   - Conexión TCP exitosa desde `tomcat` hacia `postgres:5432`.
   - Confirmación con `docker compose port postgres 5432` de que el puerto `5432` no está publicado al host.
6. **Verificación de higiene Git:** Confirmar con `git status` que ningún `.env`, `.pem`, `.p12` ni archivo de log quede rastreado, sin ejecutar `git push`.
