# Guía para trabajar en este repositorio

Lee `docs/architecture.md` y, si tocas interfaz, `docs/design.md`.

**Compilar y probar el núcleo** (Linux o macOS): en macOS `swift build` y `swift test`. En Linux, `scripts/swift-linux.sh test --filter AsterStoreTests` usa un contenedor; `BUILD=nombre` separa la carpeta de compilación para trabajar en paralelo.
**App de macOS**: `scripts/mac/build-app.sh` crea `Aster.app`. En CI, `scripts/ci/ship.sh "mensaje" rutas…` sube el cambio y `scripts/ci/watch.py <sha>` espera el resultado y descarga capturas.
**Hub**: `cd services/hub && node --test`. El cliente Swift contra un Hub de verdad: `TEST="scripts/swift-linux.sh test" scripts/ci/hub-live.sh`; en Linux no comprueba la firma de la política, en macOS sí.

**Código**
- Swift 6 en modo estricto. Sin dependencias de terceros. Sin `@unchecked Sendable` salvo con un cerrojo al lado y un motivo; sin `try!`, sin `!` en datos externos.
- Texto para la persona en español con `L("…")` o `LF("… %@", …)`; código y comentarios en inglés. Un comentario explica por qué, no qué.
- Errores para la persona: `AsterError` con un mensaje que diga qué hacer.
- Tipos pequeños, funciones cortas, nombres claros. Nada de código muerto, `TODO` ni funciones que aparenten hacer algo.
- Pruebas con `swift-testing` (`import Testing`), rápidas, sin red ni esperas reales. Prueba comportamiento, casos límite y fallos.
- Ningún secreto en el repositorio, los registros ni la auditoría.
