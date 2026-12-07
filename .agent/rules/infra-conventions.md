# Reglas de Infraestructura (Docker + Tomcat 9)
- Usar siempre sintaxis moderna de Docker Compose (`docker compose`, sin el campo obsoleto `version:`).
- Nunca commitear archivos `.pem`, `.key`, `.p12` ni `.env` reales.
- Los contenedores deben usar zonas horarias explícitas (`TZ`) y límites básicos o políticas de reinicio (`restart: unless-stopped`).
- Documentar en Markdown cualquier comando de prueba (`curl --resolve`, `openssl`) para validar cambios antes de dar una tarea por terminada.
- Todos los scripts `.sh` deben guardarse estrictamente con finales de línea **LF** (Unix), nunca CRLF, para evitar errores `\r` en contenedores Linux.
- Registrar todos los scripts `.sh` con permiso ejecutable en Git (`git update-index --chmod=+x`).
- Pasar contraseñas a `openssl` y `keytool` mediante variables de entorno (`env:` / `-storepass:env`), evitando exponerlas como argumentos en la línea de comandos.