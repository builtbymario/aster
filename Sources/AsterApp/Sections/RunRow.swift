import AsterKit
import SwiftUI

/// A finished or running piece of work that opens into its steps with their times.
struct RunRow: View {
    @Environment(AppCore.self) private var core
    var run: RunRecord
    /// In a responsibility's history the title says nothing new: the summary takes its place.
    var compact = false
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var title: String { compact ? (run.summary.isEmpty ? run.status.name : run.summary) : run.title }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(still ? nil : Theme.quick) { open.toggle() } } label: {
                HStack(spacing: Theme.Space.m) {
                    StatusIcon(status: run.status).frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(Theme.ink).lineLimit(1)
                        if !compact { Text(subtitle).foregroundStyle(Theme.inkSoft).lineLimit(1) }
                    }
                    Spacer(minLength: Theme.Space.s)
                    Text(compact ? PanelFormat.moment(run.started).capitalizedFirst : Format.time(run.started)).foregroundStyle(Theme.inkSoft).monospacedDigit()
                    Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Theme.inkFaint).rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
                }
                .font(Theme.body).frame(minHeight: compact ? 24 : 48).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint(open ? L("Ocultar los detalles") : L("Mostrar los detalles"))
            if open { details.padding(.leading, 28).padding(.vertical, Theme.Space.s) }
        }
        .accessibilityElement(children: .contain)
    }
    private var subtitle: String {
        [featureName, duration, run.summary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var duration: String? { run.ended.map { PanelFormat.fine(milliseconds: $0.timeIntervalSince(run.started) * 1000) } }
    private var featureName: String { RunRecord.featureName(run.feature) }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(run.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    StatusIcon(status: step.status).frame(width: 16)
                    Text(step.title).foregroundStyle(Theme.ink)
                    if !step.detail.isEmpty { Text(step.detail).foregroundStyle(Theme.inkSoft).lineLimit(2) }
                    Spacer(minLength: Theme.Space.s)
                    if let time = step.milliseconds { Text(PanelFormat.fine(milliseconds: time)).foregroundStyle(Theme.inkSoft).monospacedDigit() }
                }
                .accessibilityElement(children: .combine)
            }
            if run.steps.isEmpty { Text(L("No guardó pasos.")).foregroundStyle(Theme.inkSoft) }
            if let id = run.conversation, core.library.conversation(id) != nil { Button(L("Ver la conversación")) { core.destination = .conversation(id) }.buttonStyle(.link).padding(.top, Theme.Space.xs) }
        }
        .font(Theme.body)
    }
}

extension RunRecord {
    nonisolated static func featureName(_ feature: String) -> String {
        switch feature { case "mission": L("Misión"); case "lumi": "Lumi"; case "flow": "Estela"; case "chat": L("Chat"); case "system": L("Aster"); default: feature }
    }
}
