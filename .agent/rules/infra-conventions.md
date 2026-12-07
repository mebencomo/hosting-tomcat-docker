# Reglas de Infraestructura (Docker + Tomcat 9)
- Usar siempre sintaxis moderna de Docker Compose (`docker compose`, sin el campo obsoleto `version:`).
- Nunca commitear archivos `.pem`, `.key`, `.p12` ni `.env` reales.
- Los contenedores deben usar zonas horarias explícitas (`TZ`) y límites básicos o políticas de reinicio (`restart: unless-stopped`).
- Documentar en Markdown cualquier comando de prueba (`curl --resolve`, `openssl`) para validar cambios antes de dar una tarea por terminada.