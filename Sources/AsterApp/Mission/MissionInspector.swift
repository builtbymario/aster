import AsterKit
import SwiftUI

/// The plan of a mission: who does what, how far it is, what it has cost and what it has made.
struct MissionInspector: View {
    var chat: ChatModel
    var state: TranscriptState
    var body: some View {
        ScrollView {
            if let plan = chat.plan, !plan.steps.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.xl) {
                    summary(plan)
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        SectionTitle(L("Plan"))
                        VStack(alignment: .leading, spacing: 0) { ForEach(plan.steps) { StepRow(step: $0) } }
                    }
                    if !plan.files.isEmpty {
                        VStack(alignment: .leading, spacing: Theme.Space.s) {
                            SectionTitle(L("Archivos"))
                            ForEach(plan.files) { file in
                                Button { state.preview = file.url } label: { FileLine(file: file) }.buttonStyle(.plain).help(L("Ver"))
                            }
                        }
                    }
                }
                .padding(Theme.Space.l)
            } else {
                EmptyState(symbol: "list.bullet", title: L("Todavía no hay plan"), message: L("Cuando envíes el encargo verás aquí los pasos, quién los hace y lo que cuestan.")).padding(.top, 80)
            }
        }
        .background(Theme.canvas)
    }
    private func summary(_ plan: MissionPlan) -> some View {
        let done = plan.steps.count { $0.status == .completed }
        return VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(LF("%@ de %@ pasos", "\(done)", "\(plan.steps.count)")).foregroundStyle(Theme.ink)
                Spacer()
                spending(plan)
            }
            .font(Theme.body).monospacedDigit()
            Meter(value: Double(done) / Double(max(1, plan.steps.count))).accessibilityLabel(L("Progreso"))
            if let notice = plan.notice { Text(notice).font(Theme.caption).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true) }
            if chat.conversation.status == .running || chat.isRunning || plan.paused {
                HStack(spacing: Theme.Space.s) {
                    Button { chat.togglePause() } label: { Label(plan.paused ? L("Continuar") : L("Pausar"), systemImage: plan.paused ? "play" : "pause").labelStyle(TightLabel()) }.buttonStyle(.secondary)
                    Button { chat.stop() } label: { Label(L("Parar"), systemImage: "stop").labelStyle(TightLabel()) }.buttonStyle(.secondary)
                }
            }
        }
    }
    private func spending(_ plan: MissionPlan) -> some View {
        let spent = plan.cost.map(Format.money), limit = plan.budget.map(Format.money)
        let label = if let spent, let limit { LF("%@ de %@", spent, limit) } else { spent ?? limit.map { LF("Límite: %@", $0) } ?? L("Límite de gasto") }
        return Menu {
            Picker(L("Límite de gasto"), selection: Binding { plan.budget } set: { chat.limit(to: $0) }) {
                Text(L("Sin límite")).tag(Double?.none)
                // A limit that came from somewhere else stays in the list.
                ForEach(Set([0.5, 1, 2, 5, 10, 25] + [plan.budget].compactMap(\.self)).sorted(), id: \.self) { Text(Format.money($0)).tag(Double?.some($0)) }
            }
            .pickerStyle(.inline)
        } label: { Text(label).foregroundStyle(Theme.inkSoft) }
            .menuStyle(.button).buttonStyle(.plain).fixedSize().help(L("Gastado y límite de esta misión"))
    }
}

private struct StepRow: View {
    var step: MissionStep
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            StatusIcon(status: step.status).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).foregroundStyle(step.status == .idle ? Theme.inkSoft : Theme.ink).fixedSize(horizontal: false, vertical: true)
                Text([step.assignee, step.cost.map(Format.money)].compactMap(\.self).joined(separator: " · ")).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .font(Theme.body).padding(.vertical, 7).accessibilityElement(children: .combine)
    }
}

struct FileLine: View {
    var file: FileEntry
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "doc").foregroundStyle(Theme.inkSoft).frame(width: 18)
            Text(file.name).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Theme.Space.s)
            Text(Format.bytes(file.bytes)).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit()
        }
        .font(Theme.body).padding(.horizontal, Theme.Space.s).frame(height: 32).row().padding(.horizontal, -Theme.Space.s)
    }
}
