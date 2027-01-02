import AppKit
import AsterAgent
import AsterAI
import AsterFlow
import AsterKit
import SwiftUI

/// Screens of Settings, the menu bar and Estela for `--shots`.
enum PanelSnapshots {
    static func scenes(_ core: AppCore) -> [SnapshotScene] {
        sections(core) + settings(core) + sheets(core) + estela(core)
    }
    private static func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    private static func sections(_ core: AppCore) -> [SnapshotScene] {
        func activity(_ tab: String) -> SnapshotScene {
            SnapshotScene(name: "activity-\(tab)", prepare: { UserDefaults.standard.set(tab, forKey: "activityTab"); core.destination = .activity; await pause(500) }, finish: { UserDefaults.standard.removeObject(forKey: "activityTab") })
        }
        return [SnapshotScene(name: "responsibilities", prepare: { core.destination = .responsibilities; await pause(400) }), activity("log"), activity("usage"), activity("audit")]
    }
    private static func settings(_ core: AppCore) -> [SnapshotScene] {
        SettingsPane.allCases.map { pane in
            SnapshotScene(name: "settings-\(pane.rawValue)", prepare: { core.destination = .today; core.openSettings(pane); await pause(700) },
                          window: { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } },
                          finish: { if pane == SettingsPane.allCases.last { NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true }?.close() } })
        }
    }

    /// Sheets and the menu bar panel, each in a window of its own.
    private static func sheets(_ core: AppCore) -> [SnapshotScene] {
        func scene(_ name: String, @ViewBuilder _ content: @escaping () -> some View) -> SnapshotScene {
            let shown = Holder()
            return SnapshotScene(name: name, prepare: {
                let controller = NSHostingController(rootView: content().environment(core).environment(\.locale, Format.locale))
                let size = controller.sizeThatFits(in: NSSize(width: 800, height: 640)), window = NSWindow(contentViewController: controller)
                window.styleMask = [.titled, .fullSizeContentView]; window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
                window.isReleasedWhenClosed = false
                window.setContentSize(size); window.setFrameOrigin(NSPoint(x: 60, y: 60)); window.makeKeyAndOrderFront(nil)
                shown.window = window
                await pause(300)
                // A real sheet grows with what it loads.
                window.setContentSize(controller.sizeThatFits(in: NSSize(width: 800, height: 640)))
                await pause(200)
            }, window: { shown.window }, finish: { shown.window?.close(); shown.window = nil })
        }
        let model = ResponsibilitiesModel(store: core.services.store, lumi: core.panels.lumi)
        let ready = Responsibility(title: "Facturas sin pagar", brief: "Avísame si alguna factura lleva más de una semana sin pagar.", trigger: .schedule(hour: 9, minute: 0, weekdays: [2, 3, 4, 5, 6], timeZone: "Europe/Madrid"), autonomy: .prepare)
        var watched = Responsibility(title: "Concursos de hostelería", brief: "Avísame de los plazos nuevos para cafeterías en https://concursos.example/abiertos.", trigger: .interval(4 * 3600))
        watched.hub = true
        var all = [
            scene("menubar") { MenuBarPanel() },
            scene("memories") { MemoriesSheet(store: core.services.store) },
            scene("archive") { ArchiveSheet(core: core) },
            scene("responsibility-new") { ResponsibilitySheet(model: model, draft: ResponsibilityDraft()) },
            scene("responsibility-review") { ResponsibilitySheet(model: model, draft: ResponsibilityDraft(item: ready)) },
            scene("responsibility-hub") { ResponsibilitySheet(model: model, draft: ResponsibilityDraft(item: watched)) },
            scene("connect") { AddConnectionSheet(managed: ManagedPolicy()) },
            scene("connector-new") { AddConnectorSheet(known: []) },
            scene("skills") { PaneForm { SkillsSection() }.frame(width: 560, height: 560).background(Theme.canvas) },
        ]
        if let preset = ProviderPreset.builtIn("anthropic") { all.append(scene("connect-key") { AddConnectionSheet(managed: ManagedPolicy(), step: .key(preset, Connection(preset: preset))) }) }
        all += [scene("connect-plan") { AddConnectionSheet(managed: ManagedPolicy(), step: .plan(DemoConnections.sample)) }, scene("connect-forbidden") { AddConnectionSheet(managed: ManagedPolicy(), step: .plan(DemoConnections.forbidden)) }]
        if let skill = try? Skill(parsing: "---\nname: tarifas\ndescription: Calcula la tarifa de un cliente con el margen de la casa.\n---\n1. Busca el precio en precios.csv.\n2. Aplica el margen del cliente; si no tiene, un 32 %.\n3. Enseña el cálculo en una tabla y el total sin IVA.", files: ["precios.csv": "0"]) {
            all.append(scene("skill-review") { SkillSheet(subject: .init(skill: skill, source: URL(filePath: "/"), state: nil)) { _ in } })
        }
        all.append(scene("connector-review") { ReviewSheet(item: DemoConnectors.sample) { _ in } })
        for step in 0..<3 { all.append(scene("welcome-\(step + 1)") { OnboardingView(step: step) }) }
        return all
    }
    private final class Holder { var window: NSWindow? }

    private static func estela(_ core: AppCore) -> [SnapshotScene] {
        let bar = core.panels.bar
        func scene(_ name: String, _ events: [FlowEvent], then change: @escaping () -> Void = {}) -> SnapshotScene {
            SnapshotScene(name: "estela-\(name)", prepare: {
                core.destination = .today
                bar.close()
                if events.isEmpty { core.toggleEstela() } else {
                    bar.apply(.started(run: UUID(), command: "Crea una nota con lo que hablamos"))
                    for event in events { bar.apply(event) }
                }
                change()
                await pause(300)
            }, window: { NSApp.windows.first { $0 is EstelaPanel && $0.isVisible } }, finish: {
                bar.apply(.finished(FlowResult(status: .stopped, message: "", record: RunRecord(feature: "flow", title: ""))))
                bar.close()
            })
        }
        func done(_ status: RunStatus, _ message: String) -> FlowEvent {
            let steps = ["Abrir Notas", "Crear una nota", "Escribir el título"].map { RunStep(title: $0, milliseconds: 80) }
            let start = Date()
            return .finished(FlowResult(status: status, message: message, record: RunRecord(feature: "flow", title: "", status: status, started: start, ended: start.addingTimeInterval(1.24), steps: steps)))
        }
        let step = FlowEvent.stepStarted(number: 2, title: "Pulsar «Nueva nota»")
        var ring = scene("ring", [step, .target(number: 2, name: "Nueva nota", frame: UIRect(x: 300, y: 160, width: 120, height: 28))])
        // The whole window, to see the ring and the bar over it.
        ring.window = nil
        return [
            scene("idle", []),
            scene("acting", [step]),
            scene("pill", [step]) { bar.collapsed = true },
            scene("question", [.question(FlowQuestion(text: "Hay dos notas que se llaman «Reunión». ¿En cuál escribo?", options: ["Reunión, de ayer", "Reunión, del lunes", "En una nueva"]))]),
            scene("approval", [.waitingApproval(ApprovalRequest(title: "Enviar el correo a Hotel Miramar", detail: "Asunto: Propuesta de café para 2027\n\nBuenos días, Clara:\nTe adjunto la propuesta que comentamos.", tool: "mail.send", effect: .irreversible, reason: "Sale de tu Mac y no se puede deshacer.", canRemember: false))]),
            scene("paused", [step, .paused]),
            scene("done", [step, done(.completed, "Nota creada en «Reuniones».")]),
            scene("failed", [step, done(.failed, "No encuentro el botón «Nueva nota» en Notas.")]),
            ring,
        ]
    }
}
