# Usar los planes que ya pagas

Aster puede responder con la cuota de una suscripción en lugar de una clave de API, si la empresa que la vende lo permite. Aquí está qué planes valen, cómo se conectan y qué no puede hacer Aster. Las condiciones se revisaron el 31 de diciembre de 2026; las citas y los enlaces están en `docs/research/providers.md`, parte B.

## Tres reglas

1. **Solo lo que permiten las condiciones publicadas.** Si no está claro, el plan no se ofrece y la app dice por qué.
2. **Aster no lee sesiones ajenas.** Cada programa guarda la suya. Aster no abre sus archivos ni se presenta como otra app.
3. **Las reglas de cada plan están en el código.** Un plan pensado para usarse conversando no responde a Lumi, a las misiones ni a los flujos. Los demás solo responden a Lumi si lo activas en ese plan. Un flujo programado que tú hayas creado sí puede usarlos.

## Qué planes valen

| Plan | Cómo se conecta | Qué hace falta | Límites a la vista |
|---|---|---|---|
| **ChatGPT**, con Entrar con ChatGPT | Aster abre el navegador y tú aceptas | Nada más | No: OpenAI no los ofrece. Enlace a tu página de uso |
| **ChatGPT**, con Codex | El Codex de tu Mac | Codex instalado | Sí, cada ventana y cuándo se renueva |
| **GitHub Copilot** | `copilot` | `copilot login` | No |
| **Google AI Pro o Ultra** | `agy` (Antigravity) | Aster abre el navegador | No. Solo conversando |
| **SuperGrok o X Premium** | `grok` | `grok login` | No |
| **Mistral** | `vibe-acp` | `vibe --setup` | No. Lo acepta su equipo en un foro; sus condiciones no lo mencionan |
| **Kimi** | `kimi`, o una clave de Kimi Code | `kimi login` | No |
| **Alibaba Cloud** | `qwen` | `qwen` y, dentro, `/auth` | No |
| **MiniMax M Plan** | `code-acp`, o la clave del plan | `code-acp login --region global` | Con la clave. Solo conversando |
| **OpenCode Go** y otros | `opencode`, o la clave de OpenCode Go | `opencode auth login` | Con la clave |

## Qué planes no valen

| Plan | Motivo | Alternativa |
|---|---|---|
| **Claude** Pro, Max, Ultra, Team, Enterprise | [Anthropic](https://code.claude.com/docs/en/legal-and-compliance) no permite que otras apps ofrezcan entrar con Claude ni usen la cuota de sus planes | Una clave de API. Max, Ultra y Team incluyen [crédito mensual para la API](https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers); se activa en Ajustes › Facturación de claude.ai |
| **GLM Coding Plan** (Z.ai) | Solo vale en las herramientas de su lista, y Aster no está | OpenCode, o una clave de API estándar |
| **Alibaba Coding Plan**, con su clave | Solo admite herramientas de programación | Qwen Code |

## Cómo trabaja un programa de otra empresa

Los programas hablan con Aster por su entrada y salida estándar: Codex con su propio protocolo y los demás con Agent Client Protocol, versión 1.

- **Se abre cuando hace falta y se cierra solo** tras cinco minutos sin uso o al salir de Aster. No hay comprobaciones periódicas.
- **Empieza en una carpeta privada y vacía** y con un entorno mínimo: ni claves ni tokens de Aster o de tu terminal.
- **Tiene sus propias herramientas, no las de Aster.** Por eso estos modelos conversan y buscan en la web, pero no usan tus conectores ni controlan el Mac. Para eso, usa una clave de API o Entrar con ChatGPT.
- **Pregunta antes de actuar.** Cada permiso llega a Aster como una tarjeta y vale para una sola acción; «permitir siempre» no se transmite. Si el programa estaba en un modo que no pregunta, Aster lo cambia, y si no puede, no lo usa. Codex trabaja además en modo de solo lectura.
- **Recuerda su conversación.** Aster envía solo el mensaje nuevo. Si editas uno anterior o el programa se reinicia, empieza otra sesión con el historial como contexto.

Lo que el programa hace sin pedir permiso, como leer un archivo que su configuración ya autoriza, queda fuera del control de Aster. Los servidores MCP que tengas en Codex siguen las reglas de Codex.

## Entrar con ChatGPT

Aster se registra en OpenAI como app de código abierto la primera vez que entras. Los tokens se guardan en el llavero y se renuevan solos. Al desconectar, Aster pide a OpenAI que cierre la sesión; si OpenAI no lo confirma, la app te dice que lo termines en los ajustes de ChatGPT.

OpenAI pide que la app use el botón «Continuar con ChatGPT», avise la primera vez de que estás usando tu plan y lo recuerde junto al cuadro de escritura.

**Una edición de pago o alojada de Aster necesita antes la aprobación de OpenAI.** Se solicita en su [formulario](https://openai.com/form/sign-in-with-chatgpt-interest/). El identificador que den se pone en `PlanConfiguration.chatGPTClientID`, con `isCommercialEdition` activado.

## Para quien toca el código

Todo está en `Sources/AsterAI/Plans`. Para añadir un programa que hable ACP basta con una fila en `PlanPresets.swift`, con el enlace a la página que lo permite. Antes de añadirla, lee esa página y anota la fecha en `docs/research/providers.md`.
