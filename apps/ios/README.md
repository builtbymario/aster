# Aster para iPhone

Habla con el Aster de tu Mac y contesta lo que te pregunta, desde cualquier sitio. Todo sigue pasando en el Mac: el iPhone no guarda conversaciones ni claves de modelos.

Puedes ver las conversaciones, escribir, parar lo que está en marcha y permitir o no cada acción. Antes de permitir pide Face ID, Touch ID o el código; se puede cambiar en sus ajustes. **Con la app cerrada no hay conexión ni avisos**: necesitarían un servidor de notificaciones que lea algo de lo que hoy va cifrado.

## Compilar

Abre `Aster.xcodeproj` en Xcode 26 y elige el simulador. Para un iPhone de verdad, pon tu equipo de desarrollo en Signing & Capabilities y cambia el identificador `com.aster.remote` por uno tuyo. Requiere iOS 18.

`scripts/ci/ios-app.sh` hace lo mismo que el CI: traducciones, pruebas en el simulador, compilación de publicación y capturas.

## Enlazar

1. Instala el [relay](../../services/relay) y escribe su dirección en el Mac, en Ajustes › iPhone.
2. Pulsa «Conectar un iPhone» y escanea el código con esta app.

El código lleva la clave de cifrado. Trátalo como una contraseña: quien lo escanee antes que tú queda enlazado. En el Mac puedes desconectarlo cuando quieras, y el código deja de servir.

## Cómo está hecho

| Carpeta | Qué hay |
|---|---|
| `App/Core` | El estado, lo que llega del Mac y el llavero |
| `App/Screens` | Las pantallas |
| `App/Design` | Colores, medidas y Markdown |
| `App/Demo` | El ejemplo de las capturas; no va en la versión de publicación |
| `../../Sources/AsterMac/Services/Remote/Shared` | El protocolo y el cifrado, los mismos archivos que usa el Mac |
