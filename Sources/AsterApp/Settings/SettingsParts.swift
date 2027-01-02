import AppKit
import AsterKit
import AsterMac
import SwiftUI

/// The frame of every pane: grouped rows on the window's own background, with what went wrong on top.
struct PaneForm<Content: View>: View {
    var problem: String?
    @ViewBuilder var content: Content
    var body: some View {
        Form {
            if let problem { Section { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) } }
            content
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
    }
}

/// Reads a setting when it appears and hands it to the content.
struct WithSetting<Value: Equatable & Sendable, Content: View>: View {
    @State private var setting: Setting<Value>
    private let content: (Setting<Value>) -> Content
    init(read: @escaping @MainActor () async -> Value, write: @escaping @MainActor (Value) async throws -> Void, @ViewBuilder content: @escaping (Setting<Value>) -> Content) {
        _setting = State(initialValue: Setting(read: read, write: write)); self.content = content
    }
    var body: some View { content(setting).task { await setting.load() } }
}
extension Setting {
    func binding<T>(_ path: WritableKeyPath<Value, T> & Sendable, or fallback: T) -> Binding<T> {
        Binding { self.value?[keyPath: path] ?? fallback } set: { new in self.update { $0[keyPath: path] = new } }
    }
}

/// A row's title with one line that explains it.
struct Explained: View {
    var title: String, detail: String
    init(_ title: String, _ detail: String) { self.title = title; self.detail = detail }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(Theme.ink)
            Text(detail).font(Theme.caption).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A control the company may have decided. Then it stays visible, locked, and says who manages it.
struct Managed<Content: View>: View {
    var by: String?
    @ViewBuilder var content: Content
    init(_ by: String?, @ViewBuilder content: () -> Content) { self.by = by; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            content.disabled(by != nil)
            if let by { StatusLabel(LF("Lo gestiona %@", by), symbol: "lock") }
        }
    }
}
extension ManagedPolicy {
    /// The company's name when it decided this, nil when the person may.
    func lock<T>(_ value: T?) -> String? { value == nil ? nil : managerName }
}

/// A time of the day kept as minutes.
struct MinutePicker: View {
    var title: String
    @Binding var minute: Int
    var body: some View {
        DatePicker(title, selection: Binding { Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date() } set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }, displayedComponents: .hourAndMinute)
    }
}

/// US dollars; empty is no limit.
struct MoneyField: View {
    var title: String
    @Binding var amount: Double?
    var body: some View {
        LabeledContent(title) {
            HStack(spacing: Theme.Space.xs) {
                TextField(title, value: $amount, format: .number.precision(.fractionLength(0...2)).locale(Format.locale), prompt: Text(L("Sin límite"))).labelsHidden().multilineTextAlignment(.trailing).frame(width: 90).monospacedDigit()
                Text(verbatim: "$").foregroundStyle(Theme.inkSoft)
            }
        }
    }
}

// MARK: Permissions of macOS

extension AccessKind {
    var title: String {
        switch self {
        case .accessibility: L("Accesibilidad"); case .screenRecording: L("Grabación de pantalla"); case .microphone: L("Micrófono"); case .speech: L("Reconocimiento de voz")
        case .calendar: L("Calendario"); case .reminders: L("Recordatorios"); case .contacts: L("Contactos"); case .mail: L("Mail"); case .notifications: L("Notificaciones")
        }
    }
    var why: String {
        switch self {
        case .accessibility: L("Para que Estela pulse botones y escriba en tus apps.")
        case .screenRecording: L("Para que Estela vea lo que una app no describe por sí sola.")
        case .microphone: L("Para dictar y hablar con Estela.")
        case .speech: L("Para convertir tu voz en texto.")
        case .calendar: L("Para ver tu día y crear eventos cuando se lo pidas.")
        case .reminders: L("Para leer y crear recordatorios.")
        case .contacts: L("Para saber a quién te refieres por su nombre.")
        case .mail: L("Para que Lumi vea el correo nuevo y prepare borradores.")
        case .notifications: L("Para avisarte de lo que no puede esperar.")
        }
    }
    var symbol: String {
        switch self {
        case .accessibility: "accessibility"; case .screenRecording: "rectangle.dashed.badge.record"; case .microphone: "mic"; case .speech: "waveform"
        case .calendar: "calendar"; case .reminders: "checklist"; case .contacts: "person.crop.circle"; case .mail: "envelope"; case .notifications: "bell"
        }
    }
}

/// One permission: why it is needed, how it is now and the button that asks macOS.
struct AccessRow: View {
    @Environment(AppCore.self) private var core
    var kind: AccessKind
    var changed: (AccessState) -> Void = { _ in }
    @State private var state: AccessState?
    @State private var asking = false
    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: kind.symbol).foregroundStyle(Theme.inkSoft).frame(width: 20).accessibilityHidden(true)
            Explained(kind.title, kind.why)
            Spacer(minLength: Theme.Space.s)
            switch state {
            case .granted: StatusLabel(L("Activado"), symbol: "checkmark", tone: .positive)
            case .notAsked: Button(L("Activar"), action: ask).buttonStyle(.secondary).disabled(asking)
            case .denied: Button(L("Abrir Ajustes del Sistema"), action: ask).buttonStyle(.secondary).disabled(asking)
            case nil: EmptyView()
            }
        }
        .accessibilityElement(children: .contain)
        .task { await read() }
        // The person comes back from System Settings: macOS does not announce the change.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await read() } }
    }
    private func read() async { let now = await core.panels.access.state(kind); if state != now { state = now; changed(now) } }
    private func ask() {
        asking = true
        Task { state = await core.panels.access.request(kind); asking = false; if let state { changed(state) } }
    }
}

// MARK: Shortcut

/// Press it, then press the keys. Esc leaves it as it was and ⌫ removes it.
struct ShortcutField: View {
    var title: String
    var key: HotKey?
    /// Saves it and returns what went wrong.
    var save: (HotKey?) async -> String?
    @State private var recording = false
    @State private var problem: String?
    @State private var monitor: Any?
    var body: some View {
        LabeledContent {
            Button { recording ? stop() : start() } label: {
                Text(recording ? L("Pulsa las teclas…") : key?.title ?? L("Sin atajo"))
                    .foregroundStyle(recording ? Theme.accent : key == nil ? Theme.inkSoft : Theme.ink).frame(minWidth: 120)
            }
            .buttonStyle(.secondary).overlay { if recording { RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.accent, lineWidth: 2) } }
            .accessibilityLabel(LF("Atajo de %@", title)).accessibilityValue(key?.title ?? L("Sin atajo"))
        } label: {
            if let problem { Explained(title, problem) } else if recording { Explained(title, L("Esc cancela. ⌫ lo quita.")) } else { Text(title) }
        }
        .onDisappear(perform: stop)
    }
    private func start() {
        recording = true; problem = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            finish(ShortcutRules.read(event))
            return nil
        }
    }
    private func finish(_ outcome: ShortcutRules.Outcome) {
        switch outcome {
        case .cancel: stop()
        case .clear: stop(); store(nil)
        case .accept(let key): stop(); store(key)
        case .reject(let reason): problem = reason
        }
    }
    private func store(_ key: HotKey?) { Task { problem = await save(key) } }
    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
