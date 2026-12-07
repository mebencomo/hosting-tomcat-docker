# Hosting Multidominio con Apache Tomcat 9 (Java 11) y PostgreSQL 16 en Docker

Stack de producción y laboratorio para consolidar múltiples dominios (Virtual Hosts con HTTPS SNI) sobre **un único contenedor Apache Tomcat 9** (`tomcat:9.0-jdk11-temurin-noble`, Eclipse Temurin JDK 11) y **un contenedor PostgreSQL 16** (`postgres:16-bookworm`) aislado en red interna, operado mediante `./run.sh`.

---

## 1. Arquitectura

- **Apache Tomcat 9 (`tomcat:9.0-jdk11-temurin-noble`):**
  - Publica `80->8080` (HTTP) y `443->8443` (HTTPS con SNI `Http11NioProtocol` + `<SSLHostConfig>`).
  - Corre sin privilegios de `root` (`${TOMCAT_UID}:${TOMCAT_GID}`).
  - Convierte automáticamente al arranque cada certificado combinado `./certs/<dominio>.pem` (`:ro`) a PKCS12 en memoria (`/run/tomcat-ssl/<dominio>.p12` sobre `tmpfs` con `mode=0700`), validándolo con `keytool` antes de iniciar Catalina. Ningún `.p12` toca el disco del host.
  - Configuración (`server.xml`, `logging.properties`, `context.xml`), aplicaciones (`./webapps/<dominio>/`) y logs (`./logs/<dominio>/`) mapeados externamente para operar sin `docker build`.
- **PostgreSQL 16 (`postgres:16-bookworm`):**
  - Conectado exclusivamente a la red interna `backend_net` (`internal: true`), sin puertos expuestos al host.
  - Accesible desde las aplicaciones web de Tomcat mediante `postgres:5432`.
  - Datos persistidos en el volumen nombrado `postgres_data`.

---

## 2. Inicio Rápido (Entorno Local / Pruebas)

1. **Crear `.env` a partir de la plantilla:**
   ```bash
   cp .env.example .env
   # Editar .env y establecer contraseñas seguras en SSL_KEYSTORE_PASSWORD y POSTGRES_PASSWORD
   ```

2. **Generar certificados autofirmados `.pem` combinados de prueba (o copiar certificados reales en `./certs/`):**
   ```bash
   ./scripts/generate-dev-certs.sh
   ```

3. **Levantar el stack con `run.sh`:**
   ```bash
   ./run.sh up
   ```

### Subcomandos disponibles en `run.sh`

```bash
./run.sh up        # Valida precondiciones, crea directorios por dominio y levanta el stack
./run.sh status    # Muestra el estado y healthchecks de Tomcat y PostgreSQL
./run.sh logs      # Muestra logs de contenedores en tiempo real (ej. ./run.sh logs tomcat)
./run.sh restart   # Revalida certificados/dominios y recrea Tomcat sin docker build
./run.sh validate  # Ejecuta solo las validaciones de .env, server.xml y certificados
./run.sh down      # Detiene los contenedores (conserva el volumen postgres_data)
```

---

## 3. Procedimiento Repetible para Agregar un Nuevo Dominio (`dominio3.com`)

1. **Certificado TLS combinado:** Colocar `./certs/dominio3.com.pem` (archivo único con clave privada + certificado hoja + cadena intermedia, en cualquier orden).
2. **Aplicaciones web:** Crear `./webapps/dominio3.com/` y copiar `ROOT.war` (o carpeta `ROOT/`) y cualquier webapp adicional (`mi-app.war`).
3. **Configurar Virtual Host y SNI en `tomcat/conf/server.xml`:**
   - Dentro del `<Connector port="8443" ...>`, declarar **ambas** entradas `<SSLHostConfig>` (raíz y comodín `*.dominio3.com` para cubrir `www.dominio3.com`):
     ```xml
     <SSLHostConfig hostName="dominio3.com" protocols="TLSv1.2+TLSv1.3">
         <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio3.com.p12"
                      certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                      certificateKeystoreType="PKCS12" />
     </SSLHostConfig>
     <SSLHostConfig hostName="*.dominio3.com" protocols="TLSv1.2+TLSv1.3">
         <Certificate certificateKeystoreFile="/run/tomcat-ssl/dominio3.com.p12"
                      certificateKeystorePassword="${SSL_KEYSTORE_PASSWORD}"
                      certificateKeystoreType="PKCS12" />
     </SSLHostConfig>
     ```
   - Dentro de `<Engine name="Catalina" ...>`, agregar el bloque `<Host>`:
     ```xml
     <Host name="dominio3.com" appBase="webapps/dominio3.com"
           unpackWARs="true" autoDeploy="true">
         <Alias>www.dominio3.com</Alias>
         <Valve className="org.apache.catalina.valves.AccessLogValve"
                directory="logs/dominio3.com"
                prefix="access_log."
                suffix=".log"
                fileDateFormat="yyyy-MM-dd"
                rotatable="true"
                buffered="false"
                maxDays="30"
                pattern="%h %l %u %t &quot;%r&quot; %s %b %D &quot;%{Host}i&quot; &quot;%{User-Agent}i&quot;" />
         <Valve className="org.apache.catalina.valves.ErrorReportValve"
                showReport="false"
                showServerInfo="false" />
     </Host>
     ```
4. **Configurar logs de aplicación en `tomcat/conf/logging.properties`:**
   - Añadir `5dominio3.org.apache.juli.AsyncFileHandler` a la propiedad `handlers` (sin añadirlo a `.handlers`) y declarar:
     ```properties
     5dominio3.org.apache.juli.AsyncFileHandler.level = FINE
     5dominio3.org.apache.juli.AsyncFileHandler.directory = ${catalina.base}/logs/dominio3.com
     5dominio3.org.apache.juli.AsyncFileHandler.prefix = host-app.
     5dominio3.org.apache.juli.AsyncFileHandler.maxDays = 30
     5dominio3.org.apache.juli.AsyncFileHandler.encoding = UTF-8

     org.apache.catalina.core.ContainerBase.[Catalina].[dominio3.com].level = INFO
     org.apache.catalina.core.ContainerBase.[Catalina].[dominio3.com].handlers = 5dominio3.org.apache.juli.AsyncFileHandler
     org.apache.catalina.core.ContainerBase.[Catalina].[dominio3.com].useParentHandlers = false
     ```
5. **Aplicar sin reconstruir imágenes:**
   ```bash
   ./run.sh restart
   ```
   `run.sh` creará automáticamente `./logs/dominio3.com` y `./tomcat/conf/Catalina/dominio3.com`, validará `./certs/dominio3.com.pem` y recreará únicamente el contenedor `tomcat` regenerando los `.p12` en RAM.

### Renovación de Certificados `.pem`
Reemplazar `./certs/<dominio>.pem` en el host y ejecutar `./run.sh restart`.

### Convención de Logs por Dominio
- `./logs/<dominio>/access_log.YYYY-MM-DD.log`: Peticiones HTTP/HTTPS registradas por `AccessLogValve`.
- `./logs/<dominio>/host-app.YYYY-MM-DD.log`: Despliegues del `<Host>`, `ServletContext.log(...)` y salidas `System.out`/`System.err` capturadas durante peticiones HTTP gracias a `swallowOutput="true"`.
- Si un `.war` incluye Logback o Log4j2 propio, apuntar su `FileAppender` a `${catalina.base}/logs/<dominio>/<nombre-app>.log`.

---

## 4. Comandos de Validación

### 4.1. Verificación de Certificados TLS con SNI (`openssl`)
```bash
# Dominio 1 (raíz)
openssl s_client -connect 127.0.0.1:443 -servername dominio1.com </dev/null 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName

# Dominio 1 (alias www cubierto por *.dominio1.com)
openssl s_client -connect 127.0.0.1:443 -servername www.dominio1.com </dev/null 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName

# Dominio 2 (certificado independiente)
openssl s_client -connect 127.0.0.1:443 -servername dominio2.com </dev/null 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName
```

### 4.2. Verificación de Enrutamiento Virtual Host y Aislamiento de Contextos (`curl --resolve`)
```bash
# Nota: --noproxy '*' evita que variables HTTP_PROXY/HTTPS_PROXY intercepten dominios locales
# ROOT de dominio1.com y su alias www
curl --noproxy '*' -kfsS --resolve dominio1.com:443:127.0.0.1 https://dominio1.com/
curl --noproxy '*' -kfsS --resolve www.dominio1.com:443:127.0.0.1 https://www.dominio1.com/

# ROOT de dominio2.com
curl --noproxy '*' -kfsS --resolve dominio2.com:443:127.0.0.1 https://dominio2.com/

# Webapp exclusiva de dominio1.com (HTTP 200 en dominio1.com, HTTP 404 en dominio2.com)
curl --noproxy '*' -kfsS --resolve dominio1.com:443:127.0.0.1 https://dominio1.com/app-prueba/
curl --noproxy '*' -ks -o /dev/null -w "%{http_code}\n" --resolve dominio2.com:443:127.0.0.1 https://dominio2.com/app-prueba/
```

### 4.3. Verificación de Logs Separados en el Host
```bash
ls -la ./logs/dominio1.com/ ./logs/dominio2.com/
tail -n 20 ./logs/dominio1.com/access_log.*.log ./logs/dominio1.com/host-app.*.log
tail -n 20 ./logs/dominio2.com/access_log.*.log ./logs/dominio2.com/host-app.*.log
```

### 4.4. Verificación de Red Interna hacia PostgreSQL y No Exposición al Host
```bash
# Conectividad TCP interna desde Tomcat hacia postgres:5432
docker compose exec tomcat bash -c 'cat < /dev/null > /dev/tcp/postgres/5432 && echo "PostgreSQL 5432 alcanzable"'

# Confirmación de que PostgreSQL no publica el puerto 5432 en el host (devuelve vacío o ':0')
docker compose port postgres 5432 || echo "OK: Puerto 5432 no expuesto al host"
```
