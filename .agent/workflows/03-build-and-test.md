---
description: Ejecuta la Etapa 3 (Build) y Etapa 4 (Test) a partir de un spec aprobado en docs/sdlc/specs/
---

# Workflow: Build & Test desde Spec Aprobado

Antes de comenzar, lee el spec indicado por el usuario y todas las reglas en `.agent/rules/`.

Ejecuta estos 3 pasos en orden estricto (no avances al siguiente hasta completar el anterior):

## Paso 1: Planificación (Puerta humana)
1. Genera el **Implementation Plan** listando todos los archivos exactos a crear o modificar según el spec.
2. **Detente y espera aprobación explícita del usuario** antes de crear o editar archivos.

## Paso 2: Implementación (Build)
1. Una vez aprobado el plan, implementa todos los archivos respetando el spec y `.agent/rules/` al pie de la letra.
2. Verifica que `.gitignore` proteja secretos, certificados y logs antes de generar archivos locales de prueba (`.env`, certificados dev).
3. Crea los archivos de entorno local de prueba necesarios (ej. `.env` a partir de `.env.example`) con credenciales ficticias seguras.

## Paso 3: Validación (Test continuo)
1. Prepara los insumos de prueba definidos en el spec (ej. scripts de certificados autofirmados o datos de prueba).
2. Levanta el entorno y ejecuta todas las validaciones de la sección de pruebas del spec.
3. Si alguna prueba falla, diagnostica, corrige y vuelve a ejecutar hasta que todas pasen.
4. Entrega un resumen estructurado con la evidencia de cada prueba **sin ejecutar `git push`**.