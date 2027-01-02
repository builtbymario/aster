# Aster

**An AI workspace for the Mac that gets work done.** Chat with any model, hand longer work to a team of agents, let Aster operate your apps, and leave errands with a companion that only speaks up when something matters. Native, open source, no telemetry. Works alone on one Mac or with a server that a company runs itself.

- **Aster** is the workspace: conversations, projects, missions, memory, tools and connectors.
- **Estela** operates the Mac. It reads the structure of the window through Accessibility, not pictures of the screen, and runs known commands without calling a model.
- **Lumi** looks after errands between conversations: "tell me when the supplier answers", "every Monday, prepare the numbers".
- **Aster Hub** is optional, for companies: people, provider keys, policy, budgets and audit in one small server.

The app speaks Spanish and English. The documentation is in Spanish.

> **Status:** 1.0 in development. It is built and tested on macOS 26 in CI. It is not yet signed or notarised by Apple, and [several things](CONTINUE.md) still need a real account, a real iPhone or the owner's decision.

## What it does

**Any model.** Anthropic, OpenAI, Google, Grok, Mistral, DeepSeek, OpenRouter, Azure, Bedrock and other providers with an API key; Ollama, LM Studio and vLLM on your own machine; and the plans you already pay for when their terms allow it, such as ChatGPT, GitHub Copilot or Kimi ([which ones and why](docs/planes.md)). The list of models comes live from each connection, with price, context and quota when the provider publishes them. What is not known is shown as unknown. *Automatic* picks a model for each request and says why.

**Missions.** A long goal is split into steps with dependencies and given to several agents working at once, inside a budget you set. You see each step, what it cost and what it produced, and you can stop or correct it.

**Estela.** Press the shortcut and say what you want. Each step waits for the change it should cause; if it does not come, Estela tries another way or hands over to you. Touch the mouse and it lets go. Press Esc twice and everything stops.

**Lumi.** Each errand says what to watch, when to wake up and how far it may go: look, prepare, ask or act. There is no polling: one alarm for the next errand and the system's own notifications. An attention budget decides whether to interrupt you, wait for the summary or stay quiet. In a company with a Hub, an errand about public pages can go on there with the Mac switched off.

**Tools.** Files, web, documents (Word, Excel, PowerPoint, PDF), calendar, reminders, notes and mail through Apple's own apps, the terminal if you allow it, any MCP server, and skills in the open `SKILL.md` format, which you read before they can guide a model. Attach a Word, Excel, PowerPoint or PDF file and any model can read it, including the ones that only take text; sums over a spreadsheet are calculated on the Mac with every row, not guessed from a sample.

**From the iPhone.** Conversations and pending approvals, encrypted end to end. The relay in between cannot read them.

## Safety

A model can be wrong or be tricked, so it never decides what is allowed. Every tool and every step on the Mac goes through the same tested code, which answers allow, ask, hand over or block. Sending, publishing, paying and deleting always ask. Passwords, one-time codes and payments are handed to you. Text read from the web, mail or a file is data: once a conversation has read some, changes outside Aster ask first. Keys and passwords are hidden before anything reaches a provider, and personal data too if you or your company choose it, also inside pictures and PDFs. It depends on recognising them, so it is a second barrier, not a guarantee. [What it protects, and what it does not](docs/security.md).

## Install and build

Requires macOS 14 or later to run and Xcode 26 to build. There are no third-party dependencies.

```bash
scripts/mac/build-app.sh
```

That leaves `dist/Aster.app`. For a disk image:

```bash
scripts/mac/package.sh
```

Set `ASTER_SIGN_IDENTITY` and the notary variables described in that script to distribute it. Without them the app is signed locally and macOS asks to confirm the first opening.

The core also builds and tests on Linux, inside a container:

```bash
scripts/swift-linux.sh test
```

There is a command line too: `aster run "…"`, `aster models`, `aster bench`, `aster audit verify`, `aster policy check`.

## For companies

| You need | You use |
|---|---|
| Aster on some Macs, with limits | A configuration profile through your MDM ([example](docs/mdm/aster-ejemplo.mobileconfig)) |
| People, shared keys, budgets and audit | [Aster Hub](services/hub), one Node process with its own database file |
| iPhone access | [The encrypted relay](services/relay), one instance |

The Hub keeps the provider keys: the Macs never see them. It records who used which model and what it cost, not what was said.

## Speed

**On a Mac, with real apps.** Estela in CI, on a virtual Mac with macOS 26, 2 January 2027. No model takes part: these are the commands Estela understands by itself.

| | median |
|---|---|
| Read a window again when nothing changed | 0.6 ms |
| Read a window that has changed | 7 ms |
| Read a new window, Calculator | 35 ms |
| Press a key of Calculator and see its effect | 28 ms |
| Write in a field and check what it says | 6 ms |
| Press a button of a page in Safari and see its effect | 32 ms |
| "Press 7 times 8 equals" in Calculator, whole command | 223 ms |
| Open Calculator when it was closed, whole command | 1.5 s (one run) |

Opening Aster takes about half a second on that Mac, where an empty app already takes 0.4 s. At rest, with its window open and an empty workspace, it uses 41 MB of memory and 0.2 to 0.3 % of a processor.

The times of Estela are not comparable with the times other products publish, which include a model that looks at the screen. When a command does need a model, its answer is most of the wait, here too.

**Aster's own work.** Measured by `aster bench` in CI, on Linux, release build, 31 December 2026, without a network, a model or a real app in the way.

| | p95 |
|---|---|
| Open a conversation of 5,000 messages | 0.09 ms |
| Save a message | 0.8 ms |
| Search | under 6 ms |
| Estela: understand a known command | 0.5 ms |
| Estela: from text to the first action, simulated desktop | 2.4 ms |

## Repository

| Folder | Contents |
|---|---|
| `Sources`, `Tests` | The Swift package: core, Mac layer, app and command line ([architecture](docs/architecture.md)) |
| `apps/mac`, `apps/ios` | Bundle files of the Mac app; the iPhone app |
| `services/hub`, `services/relay` | Company server; encrypted relay |
| `docs` | Architecture, design, security, plans, MDM and research with its sources |
| `scripts` | Building, packaging, Linux container, CI |
| `archive`, `outputs` | Version 0.6 and earlier, kept for reference |

To work on it, start with [AGENTS.md](AGENTS.md).
