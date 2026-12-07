---
description: Ejecuta la Etapa 5 (Auditoría cruzada de seguridad, arquitectura y cumplimiento) antes de fusionar a main
---

# Workflow: Revisión Cruzada y Puerta de Deploy

Actúa como auditor técnico y de seguridad independiente. Compara el estado actual de la rama contra `main` (`git diff main...HEAD`), el spec indicado y `.agent/rules/`.

Revisa estrictamente:
1. **Cumplimiento del Spec:** ¿Todos los requisitos, mapeos externos, permisos UID/GID y scripts coinciden con el spec?
2. **Seguridad y Secretos:**
   - Confirmar que PostgreSQL no expone el puerto 5432 al host.
   - Confirmar que `.gitignore` bloquea `.env`, `*.pem`, `*.key`, `*.p12` y `logs/*`, y que ningún secreto quedó en el historial del diff.
   - Revisar `docker-entrypoint.sh` y `run.sh` para detectar manejo inseguro de contraseñas, archivos temporales o fallos silenciosos en renovaciones.
3. **Configuración Tomcat 9 y SNI:** Verificar `<Host>`, `appBase`, `AccessLogValve`, `logging.properties` y `<SSLHostConfig>` (raíz + `*.dominio`).
4. **Portabilidad:** Confirmar finales de línea **LF** en todos los `.sh`.

**Formato de salida:**
- Lista únicamente hallazgos accionables ordenados por severidad (`Crítico`, `Alto`, `Medio`, `Bajo`) con archivo y línea.
- Si no hay hallazgos críticos ni altos, declara explícitamente **APROBADO PARA MERGE**.
- No modifiques archivos ni ejecutes `git push`./