# Intent 001: Hosting Multidominio con Tomcat 9 (Java 11) y PostgreSQL en Docker

## 1. Objetivo
Consolidar el hosting de múltiples dominios en un solo contenedor Docker de **Apache Tomcat 9** (última versión estable) sobre **Java 11** (última versión estable, ej. Eclipse Temurin), acompañado de un contenedor **PostgreSQL**, con configuración, aplicaciones y logs mapeados externamente en el host y operados mediante un script `run.sh`.

## 2. Requisitos Funcionales
- **Un solo contenedor Tomcat 9** sirviendo múltiples dominios (ej. `dominio1.com`, `dominio2.com`, y sus alias `www`).
- **Enrutamiento por dominio (Virtual Hosting):** Cada dominio debe tener su propio directorio `appBase` independiente en el host, de modo que cada dominio pueda tener su propia aplicación `ROOT` (`/`) y múltiples webapps adicionales (`/app1`, `/app2`) sin colisiones entre dominios.
- **Mapeos externos (Bind Mounts) en el host:**
  - `server.xml` mapeado desde el host para poder agregar/modificar Virtual Hosts sin reconstruir la imagen.
  - Directorios de `webapps/` (separados por dominio) mapeados desde el host para desplegar `.war` directamente.
  - Directorio de `logs/` mapeado hacia el host para poder leer, monitorear (`tail -f`) y auditar los logs directamente fuera de Docker.
  - Directorio de `certs/` mapeado en modo solo lectura (`:ro`).
- **Operación simplificada con `run.sh`:**
  - Contar con un script `run.sh` en la raíz del proyecto que encapsule el comando de arranque/recreación de Docker (gestionando Tomcat y PostgreSQL de forma limpia y repetible).
- **Logs separados por dominio:**
  - Logs de acceso HTTP (`AccessLogValve`) separados en subcarpetas por dominio dentro del volumen externo (ej. `./logs/dominio1.com/`, `./logs/dominio2.com/`).
  - Separación o etiquetado claro de logs de aplicación por dominio/webapp siempre que Tomcat 9 lo permita sin sobredimensionar la configuración.
- **HTTPS con certificados `.PEM` combinados:**
  - Los certificados actuales se entregan como un único archivo `.pem` por dominio que contiene todo adentro (clave privada + certificado + cadena intermedia).
  - Tomcat 9 debe servir HTTPS para todos los dominios en el mismo puerto usando **SNI (`<SSLHostConfig>`)**.
  - Si Tomcat 9 requiere separar el `.pem` combinado (en key/cert/chain) o convertirlo a PKCS12 (`.p12`), debe automatizarse al arrancar el contenedor para no hacerlo a mano en cada renovación.
- **PostgreSQL en Docker:**
  - Contenedor PostgreSQL gestionado en el mismo stack con volumen persistente para datos.
  - Comunicación con Tomcat únicamente a través de una red interna de Docker (sin exponer el puerto 5432 al exterior en producción).

## 3. Restricciones Técnicas
- **Versiones:** Imagen oficial más reciente de `tomcat:9.0-jdk11-temurin` (verificar tag vigente) y PostgreSQL oficial.
- **Seguridad:** Ninguna contraseña, clave privada ni archivo `.pem` debe quedar versionado en Git. Usar `.env` y volúmenes `:ro` para certificados.
- **Permisos en volúmenes:** Evitar conflictos de permisos (UID/GID) en el directorio `./logs/` y `./webapps/` mapeados al host para que Tomcat escriba sin errores y el administrador pueda leerlos desde fuera sin fricción.
- **Mantenibilidad:** Agregar un nuevo dominio en el futuro debe ser un proceso repetible y documentado (añadir carpeta `webapps/<dominio>`, bloque `<Host>` y `<SSLHostConfig>` en `server.xml`, colocar el `.pem` y reiniciar con `./run.sh`).

## 4. Criterios de Éxito (Cómo validaremos que funciona)
1. Ejecutar `./run.sh` levanta Tomcat 9 y PostgreSQL sin errores.
2. Editar `tomcat/conf/server.xml` en el host y reiniciar refleja los cambios sin necesidad de hacer `docker build`.
3. Una petición HTTPS a `https://dominio1.com/` y `https://dominio2.com/` (probada con `curl --resolve` en local) devuelve cada `ROOT` correspondiente con el certificado correcto vía SNI.
4. Una petición a `https://dominio1.com/app-prueba` enruta solo a la webapp de ese dominio.
5. Los logs de acceso aparecen en el host en `./logs/dominio1.com/` y `./logs/dominio2.com/` y son legibles directamente fuera de Docker.
6. Verificación de red confirma conectividad desde Tomcat hacia el servicio `postgres` en el puerto 5432.

## 5. Preguntas abiertas para la etapa de Diseño (`spec.md`)
- ¿Conviene que `run.sh` envuelva `docker compose up -d` (recomendado por tener Tomcat + PostgreSQL + red interna) o comandos `docker run` independientes?
- ¿Conviene que Tomcat termine TLS directamente con `<SSLHostConfig>` + script de extracción del `.pem`, o convertir el `.pem` a `.p12` al arranque?
- ¿Qué estrategia exacta usar para separar logs de aplicación (JULI / `logging.properties`) por Virtual Host?