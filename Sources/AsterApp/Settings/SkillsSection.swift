import AppKit
import AsterAgent
import AsterKit
import SwiftUI

/// Instructions for a kind of work, called with "/". One that is not Aster's own works only after the person reads it.
struct SkillsSection: View {
    @Environment(AppCore.self) private var core
    @State private var entries: [SkillEntry] = []
    @State private var broken: [String: String] = [:]
    @State private var open: SkillSheet.Subject?
    @State private var problem: String?

    var body: some View {
        Section {
            ForEach(entries) { row($0) }
            ForEach(broken.sorted { $0.key < $1.key }, id: \.key) { name, reason in StatusLabel("\(name): \(reason)", symbol: "exclamationmark.triangle", tone: .warning) }
            if let problem { StatusLabel(problem, symbol: "exclamationmark.triangle", tone: .warning) }
            HStack(spacing: Theme.Space.m) {
                Text(L("Dicen a Aster cómo hacer bien un tipo de trabajo. Las usa cuando encajan, o escribe «/» en un mensaje.")).font(Theme.caption).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(L("Añadir habilidad…"), action: choose).buttonStyle(.secondary)
                    // On the section it would belong to every row.
                    .sheet(item: $open) { subject in SkillSheet(subject: subject, perform: perform) }
            }
        } header: { Text(L("Habilidades")) }
        .task { await core.panels.skills.reload(); await load() }
    }
    private func row(_ entry: SkillEntry) -> some View {
        HStack(spacing: Theme.Space.m) {
            Button { open = SkillSheet.Subject(entry) } label: {
                HStack(spacing: 0) { Explained(entry.skill.title, "/" + entry.skill.name); Spacer(minLength: Theme.Space.s) }.contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint(L("Ver sus instrucciones"))
            if entry.state == .changed { StatusLabel(L("Ha cambiado"), symbol: "arrow.triangle.2.circlepath", tone: .warning) }
            Toggle(LF("Usar %@", entry.skill.title), isOn: Binding { entry.state == .on } set: { on in
                // Turning it on accepts what it says, so it is shown first.
                if on, !entry.skill.isBuiltIn { open = SkillSheet.Subject(entry) } else { perform { try await $0.setEnabled(on, entry.skill) } }
            }).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
    private func load() async { entries = await core.panels.skills.entries(); broken = await core.panels.skills.problems() }
    private func perform(_ work: @escaping @MainActor (SkillLibrary) async throws -> Void) {
        problem = nil
        Task { do { try await work(core.panels.skills) } catch { problem = error.localizedDescription }; await load() }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = L("Elige la carpeta que contiene el archivo SKILL.md."); panel.prompt = L("Ver")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        problem = nil
        Task {
            do {
                let skill = try await core.panels.skills.preview(folder)
                open = SkillSheet.Subject(skill: skill, source: folder, state: entries.first { $0.id == skill.name }?.state)
            } catch { problem = error.localizedDescription }
        }
    }
}

/// What a skill says, and the button that accepts it.
struct SkillSheet: View {
    struct Subject: Identifiable {
        var skill: Skill
        /// Where it comes from while it is not in Aster yet.
        var source: URL?
        /// nil when there is none with that name.
        var state: SkillEntry.State?
        var id: String { skill.name }
        init(skill: Skill, source: URL?, state: SkillEntry.State?) { self.skill = skill; self.source = source; self.state = state }
        init(_ entry: SkillEntry) { self.init(skill: entry.skill, source: nil, state: entry.state) }

        /// The button that accepts what the person has read; nil when there is nothing to accept.
        var accept: String? {
            if source != nil { return state == nil ? L("Añadir") : L("Sustituir") }
            return skill.isBuiltIn || state == .on ? nil : L("Activar")
        }
    }
    @Environment(\.dismiss) private var dismiss
    var subject: Subject
    var perform: (@escaping @MainActor (SkillLibrary) async throws -> Void) -> Void

    var body: some View {
        let skill = subject.skill
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(skill.title).font(Theme.heading).foregroundStyle(Theme.ink)
                    Text(skill.summary).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                if subject.accept != nil { StatusLabel(L("Aster seguirá estas instrucciones. Acepta solo las de alguien de confianza."), symbol: "hand.raised") }
                ScrollView {
                    Text(verbatim: skill.instructions).foregroundStyle(Theme.ink).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(Theme.Space.m)
                }
                .background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card))
                if !skill.files.isEmpty { Text(LF("Incluye además: %@", skill.files.keys.sorted().formatted(.list(type: .and)))).font(Theme.caption).foregroundStyle(Theme.inkSoft).lineLimit(3) }
            }
            .font(Theme.body).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding([.horizontal, .top, .bottom], Theme.Space.xl)
            SheetFooter {
                if !skill.isBuiltIn, subject.source == nil { Button(L("Quitar habilidad")) { act { try await $0.remove(skill.name) } }.buttonStyle(.destructive) }
            } trailing: {
                if let accept = subject.accept {
                    Button(L("Ahora no")) { dismiss() }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                    Button(accept) { act(confirm) }.buttonStyle(.primary)
                } else {
                    Button(L("Cerrar")) { dismiss() }.buttonStyle(.primary).keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(width: 520, height: 520).background(Theme.canvas)
    }
    private func confirm(_ library: SkillLibrary) async throws {
        if let source = subject.source { try await library.add(subject.skill, from: source, replacing: subject.state != nil) } else { try await library.setEnabled(true, subject.skill) }
    }
    private func act(_ work: @escaping @MainActor (SkillLibrary) async throws -> Void) { dismiss(); perform(work) }
}
