# Intent 002: Soporte de Criptografía Post-Cuántica (PQC) en HTTPS Multidominio

## 1. Objetivo
Incorporar soporte de **criptografía post-cuántica híbrida (PQC)** en las comunicaciones HTTPS de todos los dominios alojados en `hosting-tomcat-docker` (intercambio de claves híbrido estándar NIST FIPS 203 sobre TLS 1.3, priorizando **`X25519MLKEM768`**), manteniendo compatibilidad hacia atrás transparente con clientes TLS clásicos y preservando intacta la plataforma de aplicaciones **Apache Tomcat 9 + Java 11** (`v1.0.0`).

## 2. Requisitos Funcionales
- **Intercambio de claves híbrido PQC sobre TLS 1.3:**
  - Negociar por defecto `X25519MLKEM768` (y soportar `SecP256r1MLKEM768`) con navegadores y clientes modernos compatibles con OpenSSL 3.5+ / BoringSSL / Go 1.24+, protegiendo el tráfico frente a ataques *Harvest Now, Decrypt Later (HNDL)*.
- **Compatibilidad hacia atrás (Fallback clásico):**
  - Mantener negociación transparente con clientes clásicos sobre TLS 1.3 (`X25519`, `secp256r1`, `secp384r1`) y clientes legados sobre TLS 1.2 (ECDHE).
- **Continuidad del flujo de certificados `.pem` combinados:**
  - El operador debe seguir entregando un único archivo `./certs/<dominio>.pem` montado en solo lectura (`:ro`) por dominio (clave privada + certificado hoja + cadena intermedia), sin conversiones ni pasos manuales en cada renovación.
- **Virtual Hosting multidominio y separación de logs con IP real:**
  - Conservar el enrutamiento por dominio y alias `www`, con `appBase` aislados en `./webapps/<dominio>/`.
  - Mantener los logs de acceso y aplicación separados en `./logs/<dominio>/` (`access_log.*` y `host-app.*`), asegurando que Tomcat y sus webapps registren la **IP real del cliente** (incluidos clientes en redes LAN privadas) y reconozcan el esquema original HTTPS (`request.isSecure() == true`).
- **Operación unificada y mejoras de auditoría en `./run.sh`:**
  - Conservar la operación mediante `./run.sh` (`up`, `down`, `restart`, `logs`, `status`, `validate`) sin requerir `docker build`.
  - Incorporar los 2 hallazgos bajos opcionales de la auditoría de `spec-001`:
    1. Uso de `trap` en `validate_pem_file` para garantizar la limpieza del directorio temporal ante errores o señales.
    2. Emisión de una advertencia explícita cuando existan certificados `./certs/*.pem` huérfanos que no correspondan a ningún `<Host>` activo en `tomcat/conf/server.xml`.

## 3. Restricciones Técnicas
- **Inamovilidad de Tomcat 9 y Java 11:** Las aplicaciones `.war` actuales requieren Apache Tomcat 9.0 sobre Eclipse Temurin JDK 11 (familia de imágenes oficiales `tomcat:9.0-jdk11-temurin-*`); no se permite migrar las webapps a versiones superiores de Java o Tomcat en esta iteración, pero sí actualizar la variante de distribución Linux base oficial de `-noble` (Ubuntu 24.04 LTS, OpenSSL 3.0) a `-resolute` (Ubuntu 26.04 LTS, OpenSSL 3.5 LTS).
- **Cero compilaciones manuales frágiles:** Utilizar imágenes Docker oficiales estables y vigentes con soporte PQC nativo, evitando mantener un `Dockerfile` con compilaciones manuales de OpenSSL, `liboqs` o `tomcat-native`.
- **Aislamiento de PostgreSQL 16:** Mantener `postgres:16-bookworm` aislado en red interna (`internal: true`), sin puertos expuestos al host y accesible únicamente desde el contenedor `tomcat`.
- **Cumplimiento estricto de `.agent/rules/infra-conventions.md`:**
  - Sintaxis moderna de Docker Compose (`compose.yaml` sin `version:`).
  - Nunca versionar `.pem`, `.key`, `.p12` ni `.env` reales.
  - Zonas horarias explícitas (`TZ`), límites de recursos (`mem_limit`, `cpus`) y `restart: unless-stopped` en todos los servicios.
  - Scripts `.sh` estrictamente con finales de línea **LF** y bit ejecutable en Git (`+x`).
  - Paso de contraseñas a `openssl` mediante variables de entorno (`env:`), nunca en argumentos de línea de comandos.

## 4. Criterios de Éxito (Cómo validaremos que funciona)
1. Un cliente TLS 1.3 con soporte PQC (`openssl s_client` 3.5+) negocia `TLSv1.3` con el grupo híbrido **`X25519MLKEM768`** por defecto contra `dominio1.com`, `www.dominio1.com` y `dominio2.com` presentando el certificado SNI correcto de cada dominio.
2. Un cliente restringido a curvas clásicas (`-groups X25519` en TLS 1.3 o `-tls1_2`) conecta exitosamente mediante fallback clásico sin errores de handshake.
3. Las peticiones HTTPS con `curl --resolve` a `dominio1.com`, `www.dominio1.com`, `dominio2.com` y `/app-prueba/` mantienen el aislamiento de contextos (`200` en `dominio1.com`, `404` en `dominio2.com`).
4. Los archivos `./logs/<dominio>/access_log.*.log` registran la **IP real del cliente** obtenida directamente del socket TCP, sin verse alterados por cabeceras `X-Forwarded-For` falsificadas por un cliente externo.
5. Colocar un `.pem` sin `<Host>` asociado en `./certs/` produce una advertencia `[run.sh][WARN]` durante `./run.sh validate` sin interrumpir los dominios válidos ni abortar el arranque de Tomcat, y `validate_pem_file` limpia sus temporales mediante `trap`.
6. PostgreSQL 16 permanece alcanzable desde Tomcat en `postgres:5432` e inaccesible desde el host.

## 5. Preguntas Abiertas para la Etapa de Diseño (`spec-002-post-quantum-tls.md`)
- ¿Por qué `tomcat:9.0-jdk11-temurin-noble` no puede negociar `X25519MLKEM768`, cómo difiere el empaquetado de `libtcnative` + OpenSSL en Linux frente a Windows en Tomcat 9.0.124, y cómo resuelve esto la variante oficial `tomcat:9.0-jdk11-temurin-resolute` (Ubuntu 26.04 LTS + OpenSSL 3.5 LTS)?
- ¿Qué ventajas y compromisos ofrece habilitar PQC directamente en Tomcat (`tomcat:9.0-jdk11-temurin-resolute` con `AprLifecycleListener` + `OpenSSLImplementation` + `<OpenSSLConf>`) frente a compilación manual, proveedor JSSE Bouncy Castle o un terminador TLS inverso (Nginx, Caddy, HAProxy)?
- ¿Cómo coordinar `run.sh` y `tomcat/bin/docker-entrypoint.sh` para advertir e ignorar de forma segura certificados `./certs/*.pem` huérfanos sin interrumpir los `<Host>` activos en `tomcat/conf/server.xml`?
