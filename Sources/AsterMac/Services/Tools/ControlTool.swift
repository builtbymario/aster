import AsterFlow
import AsterKit
import Foundation

/// Lets the agent hand Estela a task in any app. Estela asks and refuses step by step with the same gate.
struct ControlTool: Sendable {
    let flow: FlowEngine

    var tools: [any AgentTool] { [control] }

    private var control: MacTool {
        MacTool("control_mac", "Maneja las apps de este Mac como lo haría la persona: abrir, pulsar, escribir, elegir en menús y leer lo que se ve. "
                    + "Úsala solo cuando no haya una herramienta directa para lo que hace falta. Describe la tarea completa, con los nombres exactos de la app y de los botones o campos si los conoces.",
                .control, [.text("task", "Qué hay que hacer, en una o varias acciones")], external: true, title: { LF("Usar el Mac: %@", $0.text("task").brief(120)) }) { arguments, context in
            let task = try arguments.required("task")
            var steps: [String] = [], said: [String] = []
            // The task is the model's text; what counts as asked for is what the person wrote.
            for await event in flow.run(task, caller: context.state) {
                switch event {
                case .stepStarted(_, let title): context.progress(title)
                case .stepFinished(let report): steps.append(report.title + ": " + Self.word(report.outcome))
                case .say(let text): said.append(text)
                case .question(let question): said.append(question.text)
                    // The agent, not a panel, is on the other side: it can ask the person in the conversation.
                    flow.answer(.cancel)
                case .finished(let result):
                    let output = (said + [result.message] + steps).filter { !$0.isEmpty }.joined(separator: "\n")
                    guard result.status == .completed else { throw AsterError(result.status == .stopped ? .denied : .unsupported, output.capped(6000)) }
                    return ToolOutput(output.capped(20_000), summary: result.message.brief(120))
                default: break
                }
            }
            throw AsterError(.denied, L("Se ha parado antes de terminar."))
        }
    }
    private static func word(_ outcome: StepOutcome) -> String {
        switch outcome {
        case .verified: L("hecho")
        case .unverified(let why): LF("hecho, sin comprobar (%@)", why)
        case .alreadyDone: L("ya estaba")
        case .refused(let why): LF("no permitido (%@)", why)
        case .handedOff: L("lo hizo la persona")
        case .failed(let why): LF("falló (%@)", why)
        case .stopped: L("parado")
        }
    }
}
