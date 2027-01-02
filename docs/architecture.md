# Arquitectura de Aster

Aster es una app nativa de macOS con un núcleo en Swift, un servidor opcional para empresas (Aster Hub) y una app de iPhone. Tres ideas lo sostienen:

- **Aster** es el espacio de trabajo: chat, proyectos, misiones con varios agentes, memoria y herramientas, con cualquier modelo.
- **Estela** es el motor que maneja el Mac en tiempo real (`AsterFlow`).
- **Lumi** es el compañero proactivo que cuida encargos entre conversaciones (`AsterPulse`).

## Módulos

```
AsterKit      Tipos y contratos. Sin dependencias. Red (HTTPTransport, SSE), JSON, idioma.
AsterStore    SQLite + FTS5: espacio de trabajo, uso, auditoría encadenada, importación de 0.6.
AsterPolicy   Política de empresa, reglas de acción, ocultación de datos, cliente del Hub.
AsterAI       Conexiones y modelos: catálogo en vivo, adaptadores, planes, cuotas, router y presupuestos.
AsterFlow     Estela: instantáneas de la interfaz, reflejos locales, plan, ejecución, recetas, medidas.
AsterAgent    Bucle de agente, herramientas, misiones con equipo, memoria, habilidades, MCP.
AsterPulse    Lumi: encargos, señales, agenda de despertares, presupuesto de atención.
AsterCLI      `aster`: ejecutar, modelos, medir, verificar auditoría y política.
AsterMac      macOS: Accesibilidad, pantalla, voz, atajos, calendario, correo, llavero, energía.
AsterApp      La interfaz (SwiftUI). Compone todo en AppCore.
services/hub  Aster Hub (Node, sin dependencias): identidad, claves, política, presupuestos, auditoría.
services/relay Repetidor cifrado para el iPhone.
apps/ios      Aster para iPhone.
```

Dependencias: solo hacia abajo. `AsterKit` no importa nada; `AsterStore`, `AsterPolicy` y `AsterAI` solo `AsterKit`; `AsterFlow` y `AsterAgent` además `AsterPolicy`; `AsterPulse` además `AsterAgent`; `AsterMac` implementa los protocolos de los anteriores; `AsterApp` los une. Un módulo habla con otro mediante los protocolos de `AsterKit` (`WorkspaceStore`, `ModelRouting`, `PolicyGate`, `AgentRunning`, `ApprovalCenter`, `AuditLog`, `SecretStore`, `HTTPTransport`), `DesktopDriver` y `PulseHost`/`SignalSource`.

El núcleo no usa nada exclusivo de Apple: compila y se prueba en Linux y macOS. No hay dependencias de terceros.

## Reglas

1. **La seguridad está en el código, no en el prompt.** Toda acción pasa por `PolicyGate`. Lo que lee un modelo (web, correo, archivos, MCP) es dato: marca la conversación como `exposed` y desde entonces cada escritura externa pregunta.
2. **La persona manda siempre.** Si toca ratón o teclado, Estela suelta el control. Esc dos veces en un segundo lo para todo. Contraseñas, captchas y pagos se entregan a la persona.
3. **Nada irreversible sin un sí** en el momento: enviar, publicar, pagar, borrar.
4. **Sin sondeos.** Ningún temporizador periódico: notificaciones del sistema, `AXObserver`, FSEvents y una única alarma para el próximo encargo.
5. **Escrituras pequeñas.** Cada cambio toca sus filas; la interfaz recarga solo lo que cambió (`StoreChange`).
6. **El hilo principal solo pinta.** Trabajo en actores; deltas del modelo agrupados a la frecuencia de la pantalla.
7. **Se dice lo que se sabe.** Precio, cuota o contexto desconocido se muestra como desconocido, nunca se inventa.

## Presupuestos de rendimiento

| Medida | Límite |
|---|---|
| CPU en reposo, ventana cerrada | 0,1 % de media |
| Arranque hasta ventana usable | 400 ms |
| Memoria en reposo | 150 MB |
| Abrir una conversación de 5.000 mensajes | 100 ms |
| Escribir un mensaje en disco | 5 ms |
| Búsqueda en 100.000 mensajes | 50 ms |
| Estela: orden conocida, de texto a acción enviada (sin modelo) | 50 ms de proceso + lo que tarde la app |
| Estela: instantánea incremental de una ventana conocida | 15 ms |

Medido el 2 de enero de 2027 en el Mac virtual de CI, con la app de verdad y un espacio vacío:

- **Arranque: 469 y 498 ms**, por encima del límite. Una app vacía, con una ventana y nada más, tarda allí 398 ms (mediana de cinco), así que unos 400 ms son de macOS y entre 70 y 100 ms de Aster. Falta medirlo en un Mac físico.
- **Procesador en reposo, con la ventana abierta: entre 0,2 y 0,3 %.** El límite de 0,1 % es con la ventana cerrada y no está medido.
- **Memoria: 41 MB.** Es un espacio vacío; con muchas conversaciones abiertas será más.

## Estela

```
voz o texto ─► reflejo local (sin modelo) ─► acción ─► verificación
                    │ no lo entiende
                    ▼
             receta aprendida ─► acción ─► verificación
                    │ no hay
                    ▼
             plan con un modelo: pasos en JSONL que se ejecutan según llegan
```

- **Ver**: el árbol de Accesibilidad de la ventana, mantenido al día por notificaciones, no capturas de pantalla. Captura y OCR local solo cuando la app no expone su interfaz.
- **Actuar**: la acción propia del control (`AXPress`, `AXValue`), sin mover el ratón. Eventos de ratón y teclado como último recurso.
- **Comprobar**: cada paso espera el cambio que debía producir; si no llega, reintenta de otra forma y si no, replanifica.
- **Aprender**: una tarea que salió bien se guarda como receta con anclas estables y se repite sin modelo.

Las cifras publicadas salen siempre de `aster bench` o de las pruebas en un Mac real, y dicen qué miden. Las de `aster bench` usan un escritorio simulado sin latencia: miden el trabajo de Estela, no el de las apps. Leer la estructura de una app (Accesibilidad) y mirar sus píxeles son tareas distintas, así que sus tiempos no se comparan entre sí ni con los de un sistema de visión.

## Lumi

Una sola identidad y memoria. Cada **encargo** dice qué vigilar, cuándo despertar y hasta dónde puede llegar (`Autonomy`). Un despertar: reunir señales → filtro barato y local de novedades → modelo rápido solo si hay algo nuevo → modelo profundo solo si hace falta → como mucho una tarjeta por asunto. El **presupuesto de atención** decide entre interrumpir, esperar al resumen o callar. Con batería baja, calor o modo de bajo consumo, lo aplazable espera.

## Empresa

Cada organización puede usar Aster sola en el Mac, con política por MDM (`com.aster.desktop` gestionado) o con **Aster Hub**. El Hub guarda las claves de los proveedores (los equipos no las ven), reparte la política firmada, limita presupuestos y reúne la auditoría. También hace los encargos que deben seguir con el Mac apagado: `HubWork` compara lo que tienen los dos lados con lo último que acordaron, así un cambio en cualquiera llega al otro y ninguno pisa al otro. Ver `docs/hub-api.md`.

## Datos en el Mac

`~/Library/Application Support/Aster/`: `aster.sqlite` (espacio de trabajo), `audit.sqlite` (auditoría), `recipes/`, `skills/`, `Files/` (archivos que crean los agentes). Claves y tokens solo en el llavero. El `state.json` de 0.6 se importa una vez y no se modifica.
