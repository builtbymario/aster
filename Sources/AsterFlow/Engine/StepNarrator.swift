import AsterKit
import Foundation

/// Says in the person's words what a step does. Never repeats the text it types.
enum StepNarrator {
    static func title(_ step: FlowStep) -> String {
        func shown(_ target: Target) -> String { SnapshotEncoder.clean(target.text.isEmpty ? L("un control") : target.text, 60) }
        switch step {
        case .openApp(let app): return LF("Abrir %@", app)
        case .openURL(let url): return LF("Ir a %@", URL(string: url)?.host ?? url)
        case .openFile(let path): return LF("Abrir %@", (path as NSString).lastPathComponent)
        case .press(let target, .secondary): return LF("Abrir el menú de «%@»", shown(target))
        case .press(let target, .open): return LF("Abrir «%@»", shown(target))
        case .press(let target, _): return LF("Pulsar «%@»", shown(target))
        case .point(_, _, let what): return LF("Pulsar «%@»", SnapshotEncoder.clean(what, 60))
        case .check(let target, true): return LF("Activar «%@»", shown(target))
        case .check(let target, false): return LF("Desactivar «%@»", shown(target))
        case .set(let target, _, _): return LF("Rellenar «%@»", shown(target))
        case .type: return L("Escribir en «el campo activo»")
        case .key(let chord, let times): return times > 1 ? LF("Pulsar %@ %@ veces", symbols(chord), String(times)) : LF("Pulsar %@", symbols(chord))
        case .menu(let path): return LF("Menú %@", path.joined(separator: " › "))
        case .scroll: return L("Desplazar la ventana")
        case .select(let option, _): return LF("Elegir «%@»", SnapshotEncoder.clean(option, 60))
        case .search: return L("Buscar en la app")
        case .wait: return L("Esperar")
        case .closeWindow: return L("Cerrar la ventana")
        case .quitApp(let app): return LF("Cerrar %@", app)
        case .ask: return L("Preguntar")
        case .look: return L("Mirar la pantalla")
        case .say: return L("Avisar")
        case .done: return L("Terminar")
        }
    }
    /// Replaces the described name with the real one, once the control is known.
    static func title(naming title: String, _ name: String) -> String {
        guard !name.isEmpty, let open = title.firstIndex(of: "«"), let close = title.lastIndex(of: "»"), open < close else { return title }
        return title[...open] + SnapshotEncoder.clean(name, 60) + title[close...]
    }

    private static let signs = ["return": "↩", "tab": "⇥", "escape": "⎋", "delete": "⌫", "up": "↑", "down": "↓", "left": "←", "right": "→"]
    /// "⇧⌘S".
    static func symbols(_ chord: KeyChord) -> String {
        let modifiers: [(KeyChord.Modifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return modifiers.filter { chord.modifiers.contains($0.0) }.map(\.1).joined() + (chord.key == "space" ? L("Espacio") : signs[chord.key] ?? chord.key.uppercased())
    }
}
