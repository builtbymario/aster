# Diseño de Aster

Una herramienta que se abre veinte veces al día. Tranquila, nativa, rápida. Si algo no ayuda a leer, decidir o actuar, no está.

## Principios

1. **Una cosa por pantalla.** Cada vista tiene un propósito y como mucho una acción principal.
2. **El contenido es la interfaz.** Texto y datos primero; controles discretos que aparecen donde hacen falta.
3. **Lo normal, sin adornos.** Controles de macOS, comportamiento de macOS. Nada de degradados, brillos, vidrio decorativo, emojis ni mascotas.
4. **El estado se ve.** Qué está pasando, cuánto cuesta y cómo pararlo, sin abrir nada.
5. **Todo con teclado** y todo con VoiceOver.
6. **Vacío útil.** Una pantalla vacía explica en una frase para qué sirve y ofrece un solo botón.

## Fundamentos

**Color.** Neutros y un acento. Colores semánticos definidos una vez en `Theme.swift`; ninguna vista usa un color literal.

| Papel | Claro | Oscuro |
|---|---|---|
| `canvas` (contenido) | #FFFFFF | #1A1A1C |
| `raised` (tarjeta, campo) | #F6F6F7 | #242427 |
| `hover` | negro 4 % | blanco 6 % |
| `selected` | negro 7 % | blanco 10 % |
| `line` | negro 9 % | blanco 10 % |
| `ink` | #1C1C1E | #F2F2F4 |
| `inkSoft` | #5E5E64 | #A9A9B0 |
| `inkFaint` (solo decorativo) | #8E8E94 | #77777F |
| `accent` | #2B62E3 | #7FA2FF |
| `positive` | #1E7F4C | #5CC58B |
| `warning` | #9A5B00 | #E9B04F |
| `danger` | #C0362C | #FF8278 |

La barra lateral usa el material del sistema. El texto con significado cumple 4,5:1 (7:1 con «Aumentar contraste»). El color nunca es la única señal: siempre icono o palabra. El botón principal es `ink` sobre `canvas`; el acento queda para foco, enlaces, selección activa y «en marcha».

**Tipografía.** SF Pro con estilos del sistema (respetan el tamaño que elija la persona). `title` 22 semibold · `heading` 15 semibold · `body` 13 · `reading` 14 con interlineado 1,5 (respuestas) · `caption` 11. Cifras tabulares en datos. Código en SF Mono 12. Sin mayúsculas sostenidas.

**Espacio.** Rejilla de 4: 4, 8, 12, 16, 24, 32, 48. Columna de lectura de 720 pt como máximo, centrada. Filas de lista de 32 pt; con segunda línea, 48.

**Radios.** 6 controles · 10 tarjetas · 16 compositor y paneles flotantes. Un radio interior nunca supera al exterior menos su margen.

**Profundidad.** Dentro de la ventana, líneas y fondos, sin sombras. Sombra y material solo en lo que flota: barra de Estela, paleta, popovers.

**Movimiento.** 120–180 ms, ease-out, y solo para explicar un cambio. Nada en bucle fuera de un indicador pequeño mientras algo corre y la ventana está visible. «Reducir movimiento» lo quita todo.

**Iconos.** SF Symbols, peso regular, monocromos, 13–15 pt. Un icono solo, sin texto, siempre lleva ayuda y etiqueta accesible.

**Palabras.** Español de tú, frases cortas, mayúscula solo inicial. Botones con verbo: «Conectar», «Enviar correo», no «Aceptar». Un error dice qué pasó y qué hacer. Sin exclamaciones ni jerga: «encargo», «paso», «conexión», no «agente autónomo» ni «inferencia».

## Estructura

Ventana única: barra lateral (220 pt, plegable) + contenido + inspector opcional (300 pt). Mínimo 760 × 520.

```
┌──────────────┬──────────────────────────────────────────────┐
│ ✎ Nuevo chat │                                              │
│ ⌕ Buscar  ⌘K │                                              │
│              │                                              │
│ Hoy        2 │                 contenido                    │
│ Encargos     │                                              │
│ Actividad    │                                              │
│              │                                              │
│ Proyectos  + │                                              │
│  Lanzamiento │                                              │
│ Recientes    │                                              │
│  Informe Q4  │                                              │
│              │                                              │
│ ● Lista      │                                              │
└──────────────┴──────────────────────────────────────────────┘
```

Atajos: ⌘N chat · ⌘K buscar y mandar · ⌘1–3 secciones · ⌘, ajustes · ⌘. parar · ⌥Espacio Estela (pulsar: escribir; mantener: hablar) · Esc Esc parar todo.

### Hoy
La portada. De arriba abajo, y solo lo que exista:
1. Compositor («Pide algo o encarga algo…»).
2. **Te necesita**: decisiones y permisos pendientes, con sus botones.
3. **En marcha**: misiones y tareas del Mac con su paso actual y «Parar».
4. **Novedades** de Lumi: título, una línea, origen y hora; acciones al pasar el ratón.
5. **Agenda**: próximos eventos y tareas de hoy, en una lista compacta.

### Chat
Columna de lectura. La persona: burbuja `raised` a la derecha. Aster: texto sin caja. Las herramientas se resumen en una línea («Leyó 3 archivos · 1,2 s») que se despliega. El permiso aparece en su sitio: qué, por qué, y «Permitir una vez» / «Permitir siempre» / «No». Fuentes al final como chips. Acciones del mensaje (copiar, reintentar, editar) al pasar el ratón.

Compositor: campo que crece hasta 8 líneas; debajo, en una sola fila: adjuntar · herramientas · **modelo y esfuerzo** · hueco · dictar · enviar. Mientras responde, enviar es «Parar».

### Misión
Un chat con inspector: el plan como lista (hecho, en curso, pendiente, con quién lo hace), coste y archivos creados. Botones: «Pausar», «Parar».

### Selector de modelo
Popover con búsqueda. Arriba, automático: Rápido, Equilibrado, Profundo, Solo en este Mac, cada uno con el modelo que contestaría ahora y por qué. Debajo, por conexión, todos los modelos en vivo: nombre, contexto, precio por millón o «incluido en tu plan», y lo que queda de la cuota. Favoritos con estrella.

### Encargos
Lista a la izquierda, detalle a la derecha: qué cuida, cuándo mira, hasta dónde puede llegar (cuatro niveles con una frase cada uno), modelo, notas de Lumi e historial. En un Mac de empresa, **Seguir con el Mac apagado** se lo pasa al Hub: solo mira páginas web, así que desaparecen los niveles y el modelo, y una nube lo distingue en la lista. Crear: una frase en lenguaje normal y Lumi rellena el resto para revisar.

### Actividad
Tres pestañas: **Registro** (qué se hizo, paso a paso, con tiempos), **Uso** (gasto y tokens por día, modelo y proyecto; cuotas) y **Auditoría** (cadena verificada, exportar).

### Ajustes
Ventana de ajustes con lista: General · Modelos y planes · Lumi · Estela · Voz · Privacidad y permisos · Conectores · iPhone · Empresa. Lo que fija la empresa aparece bloqueado con «Lo gestiona {organización}». En Privacidad están lo que Aster recuerda (corregir y olvidar) y lo archivado (recuperar y eliminar). Archivar y eliminar se pueden deshacer desde el aviso. En Conectores están también el buscador y las habilidades; una que no es de Aster se lee entera antes de aceptarla, y otra vez si sus archivos cambian. El menú «/» del compositor ofrece las habilidades y las peticiones ya preparadas de los conectores, que se escriben en el mensaje para leerlas antes de enviarlas.

### Barra de Estela
Panel flotante de 560 pt centrado en el tercio inferior, material del sistema, radio 16. Reposo: campo y micrófono. En acción: paso actual, app, tiempo y «Parar». Se pliega a una píldora mientras trabaja. En pantalla, un anillo de 2 pt de acento sobre el control que va a tocar, con su nombre; nada más.

### Barra de menús
Icono monocromo (relleno cuando hay algo en marcha). Popover de 320 pt: entrada rápida, lo que te necesita, lo que está en marcha, próximo evento.

### Primera vez
Tres pasos, todos saltables: 1) conecta una IA (detecta lo que ya hay en el Mac: Codex, Claude Code, Ollama, claves en portapapeles solo si pulsas), 2) dile a Lumi qué cuidar (tres sugerencias), 3) permisos, cada uno con su porqué y pedidos solo al activarlos.

## Accesibilidad
Orden de foco lógico, foco visible, zonas de clic de 24 pt o más, etiquetas en todo, anuncios de estado, tamaño de texto del sistema, «Reducir transparencia», «Aumentar contraste» y «Reducir movimiento».
