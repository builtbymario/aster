# Retomar Aster 1.0

Dónde está el proyecto, qué falta y quién puede hacerlo. Actualizado el 2 de enero de 2027.

## Solo puede hacerlo el propietario

1. **Firma y notarización del Mac.** Hace falta un certificado Developer ID y una clave de notaría de App Store Connect. `scripts/mac/build-app.sh` y `scripts/mac/package.sh` ya las usan si están en el entorno. Sin ellas, macOS pide confirmar la primera apertura y cada versión nueva vuelve a pedir los permisos de Accesibilidad y de llavero.
2. **iPhone.** Equipo de desarrollo propio, ficha en App Store Connect y TestFlight. En la 0.6 los certificados del Mac no tenían su clave privada: míralo en Xcode › Settings › Apple Accounts antes de crear otros.
3. **Repetidor en Internet.** No está publicado. `services/relay` trae un `compose.yaml` que lo instala con su certificado en cualquier máquina con Docker y un dominio. Tiene que ser una sola copia, así que el proyecto `aster-relay` de Vercel, que existe sin despliegue, no sirve para esto.
4. **Permisos de proveedores.** Entrar con ChatGPT vale mientras Aster sea de código abierto y local; una edición de pago o alojada necesita la aprobación de OpenAI (`docs/planes.md`).
5. **Avisos privados de seguridad.** `docs/security.md` manda a Security › Report a vulnerability: hay que activarlo en los ajustes del repositorio.

## Falta probar con cuentas y equipos reales

- Cada proveedor de modelos con una clave real. Los adaptadores se prueban con respuestas grabadas o escritas según su documentación.
- Entrar con ChatGPT y los programas de otras empresas (Codex, Copilot, Antigravity…) con un plan de verdad.
- Conectores MCP con sus servicios reales.
- Correo, calendario, recordatorios y notas en un Mac con cuentas.
- Estela en las apps de cada día. En CI se prueba con las de Apple y una app de prueba.
- Batería durante un día de trabajo. Está medido el uso de procesador en reposo, no la energía.
- iPhone físico, con el Mac en otra red.
- Mac con Intel: el código compila para él, nadie lo ha abierto allí.

## Datos de la 0.6

Al abrir la 1.0 por primera vez se importa una vez el `state.json` de la 0.6, sin modificarlo. El código de la 0.6 está en `archive/source-checkpoints/aster-0.6` y sus descargas en `outputs/`. Esa versión no compila con Xcode 26 en macOS 26.
