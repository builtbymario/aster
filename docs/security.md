# Seguridad de Aster

Qué protege Aster, cómo y hasta dónde. Describe lo que hace el código de `AsterPolicy` y lo que fija `docs/architecture.md`. Si algo de aquí no coincide con la app, es un fallo: avísanos.

## Idea de fondo

Un modelo puede equivocarse o ser engañado, así que no decide si algo está permitido. Lo decide código sencillo y probado, `PolicyEngine`, por el que pasa cada herramienta y cada paso en el Mac. Nada de lo que un modelo, una página, un correo o un servidor MCP escriba cambia esa decisión.

Cada revisión da una de cuatro respuestas: **permitir**, **preguntar**, **entregar** el paso a la persona o **bloquear**.

## Contra qué protege

| Amenaza | Qué hace Aster | Qué queda fuera |
|---|---|---|
| **Texto que da órdenes** (web, correo, archivo) | Lo leído de fuera marca la conversación como expuesta. Desde entonces toda escritura externa pregunta y no vale ningún «permitir siempre». También pregunta antes de manejar el Mac, y antes de abrir una dirección que lleve datos personales o claves que la persona no escribió. | Puede sesgar una respuesta o un resumen. Un dato disfrazado dentro de una dirección corta puede no detectarse. |
| **Servidor MCP malicioso** | Sus respuestas son datos. Sus acciones externas preguntan; si cambia los parámetros de una herramienta, el permiso guardado deja de valer. La empresa puede limitar qué servidores se conectan. | La revisión depende de cómo esté clasificada cada herramienta: una que escriba y conste como lectura no preguntaría. Un servidor local es un programa con tus permisos: instala solo los que conozcas. |
| **Mac robado** | Claves y tokens están solo en el llavero. El token del Hub caduca y el administrador puede retirarlo. | Aster no cifra su base de datos: activa FileVault. |
| **Administrador curioso** | La auditoría que se sube dice qué se hizo, cuándo y con qué resultado, sin mensajes, claves ni texto escrito. El Hub registra modelo, consumo y coste de cada petición, no su contenido. | Las peticiones que usan el Hub pasan por él. Quien controle ese servidor podría modificarlo para leerlas. |
| **Proveedor de modelos comprometido** | Una respuesta del modelo pasa por las mismas revisiones que cualquier otra. La ocultación de datos, si está activa, reduce lo que recibe. | El proveedor ve todo lo que se le envía y no se oculta. Para lo más delicado, usa un modelo local. |
| **Hub suplantado o política alterada** | Solo https. La política va firmada con Ed25519 y se comprueba con la clave recibida en el alta. Se rechazan las antiguas y las de otra persona. | La confianza empieza en el alta: comprueba la dirección del Hub antes de aceptar una invitación. |

## Qué hace cada control

**Herramientas.** Leer se permite, y escribir dentro de Aster también. Cambiar algo fuera pregunta, salvo que la persona haya guardado un permiso, que se puede consultar y retirar. Lo irreversible pregunta siempre y nunca se recuerda. «Permitir cuando lo pida» solo vale si el mensaje de ese turno pide esa acción y nombra sus destinos; ante la duda, pregunta.

**Lumi.** Cada encargo tiene un límite: mirar, preparar, preguntar o actuar. La empresa puede fijar un máximo. Ni siquiera «actuar» permite algo irreversible sin un sí.

**Manejo del Mac (Estela).** Antes de cada paso se mira la app, la ventana, la página y el nombre real del control, no lo que el modelo dice que es.
- Pregunta antes de enviar, publicar, borrar, comprar, firmar, aceptar condiciones o dar permisos, en español e inglés y con las palabras más comunes de otros idiomas.
- Entrega a la persona contraseñas, códigos de un solo uso, tarjetas, captchas, pagos y ajustes de seguridad.
- No abre ni lee gestores de contraseñas. Las terminales están bloqueadas hasta que la persona las permita, y aun así cada orden pregunta.
- Reconoce nombres disfrazados: letras de otros alfabetos, caracteres invisibles, texto invertido.

**Direcciones web.** Solo http y https, sin usuario ni contraseña en la dirección. Se rechazan este Mac, la red privada y los servicios internos de la nube, escritos de cualquier forma. Se comprueban la primera dirección, cada redirección y las direcciones IP a las que apunta el nombre. Al manejar el navegador, las que imitan a un sitio conocido preguntan.

**Ocultación de datos.** Cambia lo que reconoce por marcas como `[EMAIL_1]` antes de enviarlo a un modelo en la nube y lo repone en la respuesta, dentro del Mac. En una imagen tapa las líneas que los contienen; de un PDF que los contiene envía solo el texto ya oculto. Lo que no puede revisar no lo envía. Reconoce correos, teléfonos, IBAN, tarjetas, DNI y NIE, números de la seguridad social de EE. UU., claves de API, tokens, claves privadas y contraseñas escritas junto a su nombre. La activa la persona o la empresa.

**Política de empresa.** Llega por MDM, por el Hub o por ambos, y se une con los ajustes de la persona: en cada punto gana lo más estricto. Sin conexión o con la política caducada sigue la última válida. Si la copia guardada se altera, se aplica una política prudente: pregunta siempre, oculta datos y limita a Lumi a preparar. Las claves están en `docs/mdm/`.

## Qué no protege

- **Un Mac ya comprometido.** Un programa malicioso con tus permisos, o alguien con tu sesión abierta, puede hacer lo mismo que tú.
- **Botones que mienten.** Si una página llama «Siguiente» a un botón que envía, Aster puede pulsarlo sin preguntar. En las páginas de pago reconocidas sí pregunta.
- **Lo que no tiene una forma reconocible.** La ocultación no detecta nombres, direcciones postales, secretos contados con otras palabras ni audio. En una imagen depende de que macOS lea bien el texto: la letra muy pequeña o escrita a mano se le puede escapar. Si solo se ocultan claves, las páginas escaneadas de un PDF no se revisan.
- **Otros idiomas.** El vocabulario completo de acciones es español e inglés.
- **Un cambio de DNS en el último instante**, entre la comprobación de una dirección y la conexión.
- **Quien administra su propio Mac** puede desconectarlo del Hub y quitar así su política. Para impedirlo, fuerza los ajustes por MDM.
- **Lo que apruebas.** Una vez que dices que sí, se hace.

## Por dónde pasan los datos

| Dato | Dónde está | A dónde sale |
|---|---|---|
| Conversaciones, memoria, proyectos | `aster.sqlite`, en tu Mac | Al modelo que elijas, solo lo que necesita cada petición |
| Claves y tokens | Llavero | A su propio servicio, para identificarte |
| Marcas de datos ocultos y su valor real | Memoria de la app | A ningún sitio |
| Auditoría | `audit.sqlite`, en tu Mac | Al Hub de tu empresa, si el Mac está dado de alta |
| Peticiones a través del Hub | No se guarda su contenido | Al proveedor, con la clave de la empresa |
| Encargos que creas en el Hub | Hub de tu empresa | A los modelos y fuentes que usen |

## Avisar de un fallo

Hazlo en privado, desde el repositorio: **Security → Report a vulnerability**. No abras una incidencia pública. Cuenta qué versión usas, los pasos para repetirlo y qué podría conseguir un atacante. No incluyas claves ni datos reales de nadie: los ejemplos inventados sirven igual.
