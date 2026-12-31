import AsterKit
import AsterMac
import SwiftUI

struct VoicePane: View {
    @Environment(AppCore.self) private var core
    @State private var languages: [VoiceChoice] = []
    @State private var voices: [VoiceChoice] = []

    var body: some View {
        let voice = core.panels.voice
        WithSetting(read: { await voice.preferences() }, write: { try await voice.save($0) }) { setting in
            PaneForm(problem: setting.problem) {
                if let value = setting.value {
                    Section(L("Lo que dices")) {
                        Picker(selection: setting.binding(\.language, or: nil)) {
                            Text(L("El de Aster")).tag(String?.none)
                            ForEach(languages) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
                        } label: { Explained(L("Idioma"), languages.first { $0.id == value.language }?.detail ?? L("Se reconoce en este Mac siempre que se puede.")) }
                        Toggle(isOn: setting.binding(\.pushToTalk, or: true)) { Explained(L("Mantener el atajo para hablar"), L("Al soltarlo se envía lo que has dicho.")) }
                        MicrophoneTest()
                    }
                    Section(L("Lo que oyes")) {
                        Toggle(L("Leer las respuestas de Estela en voz alta"), isOn: setting.binding(\.speakReplies, or: false))
                        LabeledContent(L("Voz")) {
                            HStack(spacing: Theme.Space.s) {
                                Picker(L("Voz"), selection: setting.binding(\.voice, or: nil)) {
                                    Text(L("La del sistema")).tag(String?.none)
                                    ForEach(voices) { Text(verbatim: $0.detail.isEmpty ? $0.name : "\($0.name) (\($0.detail))").tag(String?.some($0.id)) }
                                }
                                .labelsHidden().fixedSize()
                                Button(L("Escuchar")) { Task { await voice.speakSample(voice: value.voice) } }.buttonStyle(.secondary)
                            }
                        }
                    }
                    Section(L("Permisos de macOS")) { AccessRow(kind: .microphone); AccessRow(kind: .speech) }
                }
            }
            .task(id: setting.value?.language) { voices = await voice.voices(language: setting.value?.language) }
        }
        .task { languages = await voice.languages() }
    }
}

/// Shows the level of the microphone only while the person tests it.
private struct MicrophoneTest: View {
    @Environment(AppCore.self) private var core
    @State private var task: Task<Void, Never>?
    @State private var level = 0.0
    @State private var heard = ""
    @State private var problem: String?
    var body: some View {
        LabeledContent {
            HStack(spacing: Theme.Space.m) {
                if task != nil { LevelBars(level: level) }
                Button(task == nil ? L("Probar") : L("Terminar")) { task == nil ? start() : stop() }.buttonStyle(.secondary)
            }
        } label: { Explained(L("Micrófono"), problem ?? (task == nil ? L("Comprueba que Aster te oye.") : heard.isEmpty ? L("Di algo: las barras deben moverse.") : LF("Te oye: «%@»", heard))) }
        .onDisappear(perform: stop)
    }
    private func start() {
        problem = nil; heard = ""
        task = Task {
            do {
                for try await update in core.panels.voice.listen(holding: true) {
                    switch update { case .level(let value): level = Double(value); case .text(let text), .finished(let text): heard = text; case .preparing, .listening: break }
                }
            } catch { problem = error.localizedDescription }
            if !Task.isCancelled { task = nil }
        }
    }
    private func stop() { guard let task else { return }; task.cancel(); core.panels.voice.cancel(); self.task = nil; level = 0 }
}

/// The level of the voice, 0…1, in five bars. It moves only when a new level arrives.
struct LevelBars: View {
    var level: Double
    private static let shape = [0.45, 0.8, 1, 0.7, 0.4]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Self.shape.indices, id: \.self) { index in
                Capsule().fill(Theme.accent).frame(width: 3, height: max(4, 20 * Self.shape[index] * min(1, max(0, level))))
            }
        }
        .frame(width: 27, height: 20)
        .accessibilityElement().accessibilityLabel(L("Nivel del micrófono")).accessibilityValue(PanelFormat.percent(level))
    }
}
