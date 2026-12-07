# Spec 001: Hosting Multidominio con Tomcat 9 (Java 11) y PostgreSQL en Docker

- **Estado:** Propuesto (pendiente de aprobación para implementación)
- **Intent origen:** `docs/sdlc/intents/intent-001-tomcat9-multidominio.md`
- **Convenciones aplicadas:** `.agent/rules/infra-conventions.md`

---

## 1. Resumen Arquitectónico

El stack consolida múltiples dominios (Virtual Hosts) sobre **un único contenedor Apache Tomcat 9** (`tomcat:9.0-jdk11-temurin`, Eclipse Temurin JDK 11) y **un contenedor PostgreSQL 16** (`postgres:16-bookworm`), orquestados mediante **Docker Compose** (sintaxis moderna sin `version:`) detrás de un script operativo `run.sh`.

```text
Internet (HTTP :80 / HTTPS :443 con SNI)
                 │
                 ▼
┌──────────────────────────────────────────────────────────┐
│ Host                                                     │
│  ├─ ./run.sh  ──►  docker compose (compose.yaml + .env)  │
│  ├─ ./certs/<dominio>.pem (:ro)                          │
│  ├─ ./tomcat/conf/{server.xml,logging.properties,...}    │
│  ├─ ./webapps/<dominio>/{ROOT.war, app1.war, ...}        │
│  └─ ./logs/<dominio>/{access_log.*, host-app.*}          │
└───────────────────────────┬──────────────────────────────┘
                            │
        ┌───────────────────┴───────────────────┐
        ▼ (80->8080, 443->8443)                 ▼ (solo red interna backend_net :5432)
┌───────────────────────────────┐       ┌───────────────────────────────┐
│ Container: tomcat             │       │ Container: postgres           │
│ tomcat:9.0-jdk11-temurin      │──────►│ postgres:16-bookworm          │
│ - UID:GID del host            │ TCP   │ - Volumen: postgres_data      │
│ - tmpfs: /run/tomcat-ssl      │ 5432  │ - Sin puertos publicados      │
│   (.pem -> .p12 al arranque)  │       │ - Healthcheck: pg_isready     │
└───────────────────────────────┘       └───────────────────────────────┘
```

---

## 2. Resolución de Preguntas Abiertas

### 2.1. ¿`run.sh` envolviendo `docker compose` o `docker run` independientes?

**Decisión:** `run.sh` envolverá **`docker compose`** sobre un archivo `compose.yaml` moderno (sin el atributo obsoleto `version:`).

**Justificación:**
- **Aislamiento de red declarativo:** Crea y gestiona automáticamente la red interna `backend_net` con resolución DNS interna (`postgres:5432`) sin exponer PostgreSQL en el host.
- **Orden de arranque fiable:** Permite usar `healthcheck` (`pg_isready`) en PostgreSQL junto con `depends_on: condition: service_healthy` en Tomcat.
- **Idempotencia y mantenibilidad:** Centraliza volúmenes nombrados (`postgres_data`), montajes `tmpfs`, variables `.env`, zona horaria (`TZ`), límites de recursos (`mem_limit`, `cpus`) y políticas de reinicio (`restart: unless-stopped`).
- **Valor agregado de `run.sh`:** Antes de invocar `docker compose`, `run.sh` valida precondiciones (existencia de `.env`, presencia de certificados `.pem`, creación previa de carpetas `./logs/<dominio>`, `./webapps/<dominio>` y `./tomcat/conf/Catalina/<dominio>` con el `UID:GID` del usuario del host para impedir que el demonio de Docker las cree como `root`). Soportará subcomandos (`up` por defecto, `down`, `restart`, `logs`, `status`, `validate`).

---

### 2.2. Manejo del `.pem` combinado con SNI (`<SSLHostConfig>`) en Tomcat 9

#### Evaluación de alternativas en Tomcat 9 (`Http11NioProtocol` / JSSE)

| Alternativa | Cómo funciona en Tomcat 9 | Problemas / Ventajas reales |
| :--- | :--- | :--- |
| **A. Lectura directa del `.pem` combinado (`PEMFile`)** | `SSLUtilBase` usa `org.apache.tomcat.util.net.jsse.PEMFile`. Si se define solo `certificateFile` (omitiendo `certificateKeyFile`), lee clave privada y certificados del mismo archivo. | **Frágil ante proveedores heterogéneos:** `PEMFile` carga los bloques `CERTIFICATE` en orden secuencial estricto; si el `.pem` trae `Intermedio -> Hoja` en lugar de `Hoja -> Intermedio`, `KeyStore.setKeyEntry()` aborta con `Private key does not match public key of first certificate`. También falla con ciertos encabezados `Bag Attributes` o parámetros EC adicionales. |
| **B. Script que separa el `.pem` en `cert.pem`, `key.pem`, `chain.pem`** | Un `entrypoint` trocea los bloques PEM a un directorio temporal y usa `certificateFile` + `certificateKeyFile` + `certificateChainFile`. | Exige lógica extra (`openssl x509 -modulus` / `pubkey`) para distinguir cuál bloque `CERTIFICATE` es el certificado hoja frente a las CAs intermedias si vienen desordenados, y sigue dependiendo del parser `PEMFile` de Tomcat. |
| **C. Conversión automática `.pem` -> PKCS12 (`.p12`) en RAM al arranque (Elegida)** | El `entrypoint` convierte cada `./certs/<dominio>.pem` (`:ro`) a `/run/tomcat-ssl/<dominio>.p12` (`tmpfs` en memoria) con `openssl pkcs12 -export` y lo valida con `keytool`. | **Robusta y nativa en Java 11:** `openssl pkcs12 -export` empareja criptográficamente la clave privada con el certificado hoja **sin importar el orden de los bloques en el `.pem`**, ensambla la cadena intermedia automáticamente, ignora texto fuera de bloques PEM y genera un keystore `PKCS12` (estándar nativo de JDK 11, JEP 229) compatible con claves RSA y ECDSA. |

**Decisión:** **Alternativa C — Conversión automática `.pem` -> `.p12` en `tmpfs` (`/run/tomcat-ssl`) durante el `entrypoint` del contenedor**, combinada con `<SSLHostConfig>` en `server.xml`.

#### Flujo exacto del `entrypoint` (`tomcat/bin/docker-entrypoint.sh`)
1. `./certs/` del host se monta en `/usr/local/tomcat/certs-ro:ro` (el host conserva únicamente sus `.pem` originales intactos).
2. `/run/tomcat-ssl` se monta como `tmpfs` (`mode=0700`, propiedad del `UID:GID` del proceso Tomcat), por lo que **ningún archivo `.p12` ni clave derivada se escribe jamás en disco ni puede filtrarse a Git**.
3. Al iniciar o reiniciar el contenedor, el script itera sobre `/usr/local/tomcat/certs-ro/*.pem` y ejecuta:
   ```bash
   openssl pkcs12 -export \
     -in "/usr/local/tomcat/certs-ro/${domain}.pem" \
     -inkey "/usr/local/tomcat/certs-ro/${domain}.pem" \
     -out "/run/tomcat-ssl/${domain}.p12" \
     -name "${domain}" \
     -passout "pass:${SSL_KEYSTORE_PASSWORD}"
   ```
4. Acto seguido verifica compatibilidad directa con el JDK 11 mediante:
   ```bash
   keytool -list \
     -keystore "/run/tomcat-ssl/${domain}.p12" \
     -storetype PKCS12 \
     -storepass "${SSL_KEYSTORE_PASSWORD}" >/dev/null
   ```
   Si un `.pem` no contiene clave privada o está truncado, el contenedor falla de inmediato con un error explícito indicando qué dominio falló antes de arrancar Catalina.
5. **Renovación sin fricción:** Reemplazar `./certs/dominio1.com.pem` en el host y ejecutar `./run.sh restart` regenera los `.p12` en memoria en ~1 segundo, sin `docker build` ni pasos manuales con `openssl`.

#### Regla crítica de SNI en Tomcat 9 para dominio raíz (`apex`) + `www`
En Tomcat 9 existe una asimetría importante entre el enrutamiento HTTP (`<Host>`) y la negociación TLS SNI (`<SSLHostConfig>`):
- En `<Engine>`, un solo `<Host name="dominio1.com">` acepta `<Alias>www.dominio1.com</Alias>`.
- En `<Connector SSLEnabled="true">`, **`<SSLHostConfig>` NO soporta `<Alias>`**, y el comodín `hostName="*.dominio1.com"` hace match con `www.dominio1.com` (y otros subdominios de primer nivel), pero **NO hace match con el dominio raíz `dominio1.com`**.
- Por lo tanto, para cada dominio alojado se declaran **dos entradas `<SSLHostConfig>`** apuntando al mismo `.p12` en `/run/tomcat-ssl/<dominio>.p12`:

```xml
<Connector port="8443"
           protocol="org.apache.coyote.http11.Http11NioProtocol"
           maxThreads="200"
           SSLEnabled="true"
           scheme="https"
           secure="true"
           defaultSSLHostConfigName="dominio1.com">

    <!-- Dominio 1: raíz (apex) y subdominios (incluye www.dominio1.com) -->
    <SSLHostConfig hostName="dominio1.com" protocols="TLSv1.2+TLSv1.3">
        <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio1.com.p12"
                     certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                     certificateKeystoreType="PKCS12" />
    </SSLHostConfig>
    <SSLHostConfig hostName="*.dominio1.com" protocols="TLSv1.2+TLSv1.3">
        <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio1.com.p12"
                     certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                     certificateKeystoreType="PKCS12" />
    </SSLHostConfig>

    <!-- Dominio 2: raíz (apex) y subdominios (incluye www.dominio2.com) -->
    <SSLHostConfig hostName="dominio2.com" protocols="TLSv1.2+TLSv1.3">
        <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio2.com.p12"
                     certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                     certificateKeystoreType="PKCS12" />
    </SSLHostConfig>
    <SSLHostConfig hostName="*.dominio2.com" protocols="TLSv1.2+TLSv1.3">
        <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio2.com.p12"
                     certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                     certificateKeystoreType="PKCS12" />
    </SSLHostConfig>
</Connector>
```
> Nota: Tomcat 9 expande variables `${SSL_KEYSTORE_PASSWORD}` en `server.xml` cuando se habilita `-Dorg.apache.tomcat.util.digester.PROPERTY_SOURCE=org.apache.tomcat.util.digester.EnvironmentPropertySource` en `CATALINA_OPTS`, evitando hardcodear contraseñas en `server.xml`.

---

### 2.3. Estrategia exacta para separar logs por Virtual Host

La separación en `./logs/<dominio>/` se implementa en **dos niveles complementarios sin sobredimensionar Tomcat 9**:

1. **Logs de Acceso HTTP (`AccessLogValve` en `tomcat/conf/server.xml`):**
   Cada bloque `<Host>` declara su propia válvula apuntando a `logs/<dominio>`:
   ```xml
   <Host name="dominio1.com" appBase="webapps/dominio1.com"
         unpackWARs="true" autoDeploy="true">
       <Alias>www.dominio1.com</Alias>
       <Valve className="org.apache.catalina.valves.AccessLogValve"
              directory="logs/dominio1.com"
              prefix="access_log."
              suffix=".log"
              rotatable="true"
              maxDays="30"
              pattern="%h %l %u %t &quot;%r&quot; %s %b %D &quot;%{Host}i&quot; &quot;%{User-Agent}i&quot;" />
   </Host>
   ```

2. **Logs de Contenedor, Despliegue y Aplicación (`JULI` + `swallowOutput="true"`):**
   - **En `tomcat/conf/context.xml`:** Se configura `<Context swallowOutput="true">`. Esto intercepta cualquier `System.out` y `System.err` emitido por las webapps durante el procesamiento de peticiones HTTP y lo redirige a `ServletContext.log(...)` bajo la jerarquía del Virtual Host correspondiente.
   - **En `tomcat/conf/logging.properties`:** Se registra un `AsyncFileHandler` dedicado por cada `<Host>` en la lista global `handlers` (sin añadirlo a `.handlers` raíz) y se vincula al logger `org.apache.catalina.core.ContainerBase.[Catalina].[<dominio>]` con `useParentHandlers = false`:
     ```properties
     handlers = 1catalina.org.apache.juli.AsyncFileHandler, \
                2localhost.org.apache.juli.AsyncFileHandler, \
                3dominio1.org.apache.juli.AsyncFileHandler, \
                4dominio2.org.apache.juli.AsyncFileHandler, \
                java.util.logging.ConsoleHandler

     3dominio1.org.apache.juli.AsyncFileHandler.level = FINE
     3dominio1.org.apache.juli.AsyncFileHandler.directory = ${catalina.base}/logs/dominio1.com
     3dominio1.org.apache.juli.AsyncFileHandler.prefix = host-app.
     3dominio1.org.apache.juli.AsyncFileHandler.maxDays = 30
     3dominio1.org.apache.juli.AsyncFileHandler.encoding = UTF-8

     org.apache.catalina.core.ContainerBase.[Catalina].[dominio1.com].level = INFO
     org.apache.catalina.core.ContainerBase.[Catalina].[dominio1.com].handlers = 3dominio1.org.apache.juli.AsyncFileHandler
     org.apache.catalina.core.ContainerBase.[Catalina].[dominio1.com].useParentHandlers = false
     ```

3. **Límite técnico conocido y convención para `.war` con Logback/Log4j2:**
   - Hilos en segundo plano fuera del ciclo HTTP (`ScheduledExecutorService`) o frameworks como Logback/Log4j2 con `ConsoleAppender` propio escriben al `stdout` global de la JVM (`logs/catalina.YYYY-MM-DD.log` / `docker compose logs`).
   - Si una aplicación usa Logback/Log4j2 y requiere archivo propio, basta configurar su `FileAppender` hacia `${catalina.base}/logs/<dominio>/<app>.log`, directorio que ya existe y tiene permisos de escritura.

---

## 3. Diseño Detallado del Stack

### 3.1. Imágenes Base y Configuración de Contenedores
- **Tomcat:** `tomcat:9.0-jdk11-temurin-noble` (imagen oficial de Apache Tomcat 9.0 sobre Eclipse Temurin JDK 11 LTS y Ubuntu 24.04 Noble; incluye `openssl`, `curl` y `keytool`, evitando mantener un `Dockerfile` propio).
  - Puertos: `"80:8080"` y `"443:8443"` (Tomcat escucha en puertos no privilegiados `8080` con `redirectPort="8443"` y `8443` con TLS/SNI).
  - Usuario: `${TOMCAT_UID}:${TOMCAT_GID}` (por defecto el UID/GID del administrador en el host, p. ej. `1000:1000`).
  - Zona horaria y JVM: `TZ=${TZ}` y `CATALINA_OPTS` con `-Duser.timezone=${TZ}`, `-Djava.security.egd=file:/dev/./urandom`, `-Dorg.apache.tomcat.util.digester.PROPERTY_SOURCE=org.apache.tomcat.util.digester.EnvironmentPropertySource` y límites de heap configurables (`TOMCAT_JAVA_OPTS`).
  - Resiliencia y límites: `restart: unless-stopped`, `mem_limit: ${TOMCAT_MEM_LIMIT:-1g}`, `cpus: ${TOMCAT_CPUS:-1.5}`.
- **PostgreSQL:** `postgres:16-bookworm` (imagen oficial estable).
  - Red: Conectado únicamente a `backend_net` (`internal: true` para aislamiento estricto de salida a Internet, sin sección `ports:`).
  - Persistencia: Volumen nombrado `postgres_data:/var/lib/postgresql/data`.
  - Zona horaria: `TZ=${TZ}` y `PGTZ=${TZ}`.
  - Resiliencia y límites: `restart: unless-stopped`, `mem_limit: ${POSTGRES_MEM_LIMIT:-512m}`, `cpus: ${POSTGRES_CPUS:-1.0}`, `healthcheck` con `pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}`.

### 3.2. Estructura de Archivos en el Host

```text
hosting-tomcat-docker/
├── .agent/rules/infra-conventions.md
├── .env                          # Ignorado en Git (secretos, UID/GID, TZ, límites)
├── .env.example                  # Plantilla versionada sin secretos reales
├── .gitignore                    # Bloquea *.pem, *.key, *.p12, .env, logs/*
├── compose.yaml                  # Stack Docker Compose moderno (sin version:)
├── run.sh                        # CLI operativa (up, down, restart, logs, status, validate)
├── README.md                     # Guía operativa, alta de dominios y comandos de validación
├── certs/                        # Montado :ro en /usr/local/tomcat/certs-ro
│   ├── .gitkeep
│   ├── dominio1.com.pem          # Ignorado en Git (key + cert + chain combinados)
│   └── dominio2.com.pem          # Ignorado en Git
├── logs/                         # Montado rw en /usr/local/tomcat/logs
│   ├── dominio1.com/             # access_log.* y host-app.*
│   └── dominio2.com/
├── scripts/
│   └── generate-dev-certs.sh     # Genera .pem combinados autofirmados con SAN para pruebas locales
├── tomcat/
│   ├── bin/
│   │   └── docker-entrypoint.sh  # Convierte certs/*.pem -> /run/tomcat-ssl/*.p12 y lanza catalina.sh
│   └── conf/
│       ├── server.xml            # Conectores 8080/8443, SNI <SSLHostConfig> y <Host> por dominio
│       ├── logging.properties    # JULI AsyncFileHandler separados por dominio
│       ├── context.xml           # <Context swallowOutput="true">
│       └── Catalina/             # Descriptores de contexto generados en tiempo de ejecución
└── webapps/                      # Montado rw en /usr/local/tomcat/webapps
    ├── dominio1.com/
    │   ├── ROOT/                 # https://dominio1.com/
    │   └── app-prueba/           # https://dominio1.com/app-prueba
    └── dominio2.com/
        └── ROOT/                 # https://dominio2.com/
```

### 3.3. Estrategia de Permisos (`UID/GID`) sin Conflictos
Al ejecutar Tomcat como `${TOMCAT_UID}:${TOMCAT_GID}` (no `root`):
1. `run.sh` detecta `id -u` e `id -g` (o respeta los valores definidos en `.env`) y crea previamente `./logs/<dominio>`, `./webapps/<dominio>` y `./tomcat/conf/Catalina/<dominio>` con el propietario del host.
2. Los directorios internos efímeros donde Tomcat necesita escribir (`/usr/local/tomcat/work`, `/usr/local/tomcat/temp` y `/run/tomcat-ssl`) se montan como `tmpfs` con `uid=${TOMCAT_UID},gid=${TOMCAT_GID}` (o `mode=1777` / `0700` según corresponda).
3. Resultado: Tomcat despliega `.war` y rota logs sin errores `Permission denied`, y el operador en el host puede ejecutar `tail -f logs/dominio1.com/*`, borrar o copiar `.war` sin `sudo`.

---

## 4. Procedimiento Repetible para Agregar un Nuevo Dominio (`dominio3.com`)

1. **Certificado:** Copiar el archivo combinado `./certs/dominio3.com.pem` (clave privada + certificado + cadena intermedia).
2. **Directorios:** Crear `./webapps/dominio3.com/ROOT` (o colocar `ROOT.war`) y `./logs/dominio3.com` (o dejar que `./run.sh` cree la carpeta de logs automáticamente a partir de los `<Host>` declarados en `server.xml`).
3. **`tomcat/conf/server.xml`:**
   - Añadir `<SSLHostConfig hostName="dominio3.com">` y `<SSLHostConfig hostName="*.dominio3.com">` apuntando a `/run/tomcat-ssl/dominio3.com.p12`.
   - Añadir `<Host name="dominio3.com" appBase="webapps/dominio3.com">` con `<Alias>www.dominio3.com</Alias>` y su `<Valve className="org.apache.catalina.valves.AccessLogValve" directory="logs/dominio3.com" ... />`.
4. **`tomcat/conf/logging.properties`:** Añadir el handler `<N>dominio3.org.apache.juli.AsyncFileHandler` y asociarlo a `org.apache.catalina.core.ContainerBase.[Catalina].[dominio3.com]`.
5. **Aplicar cambios (sin `docker build`):** Ejecutar `./run.sh restart`.

---

## 5. Plan de Validación y Comandos de Prueba

Antes de dar la implementación por terminada se ejecutarán y documentarán las siguientes pruebas:

### 5.1. Verificación de Certificados SNI por Dominio (`openssl`)
```bash
# Debe presentar CN/SAN de dominio1.com
openssl s_client -connect 127.0.0.1:443 -servername dominio1.com </dev/null 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName

# Debe presentar CN/SAN de dominio1.com también para el alias www
openssl s_client -connect 127.0.0.1:443 -servername www.dominio1.com </dev/null 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName

# Debe presentar CN/SAN de dominio2.com (distinto al de dominio1.com)
openssl s_client -connect 127.0.0.1:443 -servername dominio2.com </dev/null 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName
```

### 5.2. Verificación de Enrutamiento Virtual Host y Contextos (`curl --resolve`)
```bash
# ROOT de dominio1.com (y su alias www)
curl -kfsS --resolve dominio1.com:443:127.0.0.1 https://dominio1.com/
curl -kfsS --resolve www.dominio1.com:443:127.0.0.1 https://www.dominio1.com/

# ROOT de dominio2.com (contenido independiente)
curl -kfsS --resolve dominio2.com:443:127.0.0.1 https://dominio2.com/

# Webapp exclusiva de dominio1.com (200 en dominio1.com, 404 en dominio2.com)
curl -kfsS --resolve dominio1.com:443:127.0.0.1 https://dominio1.com/app-prueba/
curl -ks -o /dev/null -w "%{http_code}\n" --resolve dominio2.com:443:127.0.0.1 https://dominio2.com/app-prueba/
```

### 5.3. Verificación de Logs en el Host y Cambio en Caliente de `server.xml`
```bash
# Confirmar escritura y permisos de lectura directa en el host por dominio
ls -la ./logs/dominio1.com/ ./logs/dominio2.com/
tail -n 20 ./logs/dominio1.com/access_log.*.log ./logs/dominio1.com/host-app.*.log
```

### 5.4. Verificación de Conectividad Interna Tomcat -> PostgreSQL (`:5432`) y No Exposición Externa
```bash
# Desde dentro del contenedor tomcat hacia el hostname interno 'postgres' en puerto 5432
docker compose exec tomcat bash -c 'cat < /dev/null > /dev/tcp/postgres/5432 && echo "PostgreSQL 5432 alcanzable"'

# Confirmar que PostgreSQL no publica puertos en el host
docker compose port postgres 5432 || echo "OK: Puerto 5432 no expuesto al host"
```
