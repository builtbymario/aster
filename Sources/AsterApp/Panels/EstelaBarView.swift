import AsterFlow
import AsterKit
import SwiftUI

/// Estela's bar: one line that says what happens now, and the buttons for what the person can do about it.
struct EstelaBarView: View {
    @Environment(AppCore.self) private var core
    @Environment(\.accessibilityReduceMotion) private var still
    var model: EstelaModel
    /// Room around the bar for its shadow.
    static let margin: CGFloat = 28
    var resized: (CGSize) -> Void

    var body: some View {
        Group {
            if model.collapsed, model.isRunning { pill } else { bar }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Self.margin)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
        .animation(still ? nil : Theme.quick, value: model.phase)
        .tint(Theme.accent)
    }

    /// While Estela works on something long: out of the way, and one click from coming back.
    private var pill: some View {
        Button { model.collapsed = false } label: {
            HStack(spacing: Theme.Space.s) {
                Spinner()
                Text(stepTitle ?? L("Pensando…")).font(Theme.body).foregroundStyle(Theme.ink).lineLimit(1).frame(maxWidth: 240).fixedSize()
            }
            .padding(.horizontal, Theme.Space.l).frame(height: 36).contentShape(.capsule)
        }
        .buttonStyle(.plain).floating(radius: 18).accessibilityLabel(L("Estela está trabajando")).accessibilityHint(L("Muestra la barra"))
    }
    private var bar: some View {
        content.font(Theme.body).padding(Theme.Space.l).frame(width: Theme.Width.bar).floating()
            .accessibilityElement(children: .contain).accessibilityLabel("Estela")
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle: EstelaField(model: model)
        case .listening: listening
        case .understanding: working(L("Pensando…"))
        case .acting(let step): working(step.title, number: step.number)
        case .question(let question): EstelaQuestion(model: model, question: question)
        case .approval(let request): approval(request)
        case .handOff(let reason): waiting("hand.point.up.left", L("Te toca a ti"), reason)
        case .paused: waiting("pause.circle", L("Has tomado el control"), L("Estela espera. Sigue cuando quieras."))
        case .finished(let outcome): finished(outcome)
        case .needsPermission: permission
        }
    }
    private var stepTitle: String? { if case .acting(let step) = model.phase { step.title } else { nil } }

    private var listening: some View {
        HStack(spacing: Theme.Space.m) {
            LevelBars(level: model.level)
            Text(model.text.isEmpty ? L("Te escucho…") : model.text).font(Theme.reading).foregroundStyle(model.text.isEmpty ? Theme.inkSoft : Theme.ink).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            IconButton(L("Cancelar"), symbol: "xmark") { model.cancelListening() }
            Button(L("Enviar")) { model.endListening() }.buttonStyle(.primary)
        }
    }
    private func working(_ title: String, number: Int? = nil) -> some View {
        HStack(spacing: Theme.Space.m) {
            ProgressView().controlSize(.small).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.reading).foregroundStyle(Theme.ink).lineLimit(1)
                if model.escapeHint { Text(L("Pulsa Esc otra vez para parar")).font(Theme.caption).foregroundStyle(Theme.warning) } else {
                    HStack(spacing: Theme.Space.xs) {
                        Text([number.map { LF("Paso %@", "\($0)") }, model.app.isEmpty ? nil : model.app, model.note.isEmpty ? nil : model.note].compactMap(\.self).joined(separator: " · ")).lineLimit(1)
                        if let started = model.started { ElapsedTime(since: started) }
                    }
                    .font(Theme.caption).foregroundStyle(Theme.inkSoft)
                }
            }
            Spacer(minLength: Theme.Space.s)
            IconButton(L("Reducir la barra"), symbol: "chevron.down") { model.collapsed = true }
            Button(L("Parar")) { model.stop() }.buttonStyle(.secondary).help(L("Esc dos veces"))
        }
    }
    private func approval(_ request: ApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            headline("hand.raised", Theme.accent, request.title, request.reason)
            if !request.detail.isEmpty {
                Text(request.detail).foregroundStyle(Theme.ink).lineLimit(8).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(Theme.Space.m)
                    .background(Theme.hover, in: .rect(cornerRadius: Theme.Radius.control))
            }
            HStack(spacing: Theme.Space.s) {
                Button(L("Permitir una vez")) { core.approvals.decide(request.id, .allowOnce) }.buttonStyle(.primary)
                if request.canRemember { Button(L("Permitir siempre")) { core.approvals.decide(request.id, .allowAlways) }.buttonStyle(.secondary) }
                Button(L("No")) { core.approvals.decide(request.id, .deny) }.buttonStyle(.secondary)
                Spacer(minLength: 0)
                Button(L("Parar")) { model.stop() }.buttonStyle(.secondary)
            }
        }
    }
    private func waiting(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: Theme.Space.m) {
            headline(symbol, Theme.accent, title, detail)
            Spacer(minLength: Theme.Space.s)
            Button(L("Parar")) { model.stop() }.buttonStyle(.secondary)
            Button(L("Seguir")) { model.resume() }.buttonStyle(.primary)
        }
    }
    private func finished(_ outcome: EstelaModel.Outcome) -> some View {
        HStack(spacing: Theme.Space.m) {
            switch outcome.kind {
            case .done where outcome.unconfirmed: headline("questionmark.circle", Theme.warning, outcome.message, L("Un paso no se pudo comprobar en pantalla. Échale un vistazo."))
            case .done: headline("checkmark.circle", Theme.positive, outcome.message, Self.detail(outcome))
            case .stopped: headline("stop.circle", Theme.inkSoft, outcome.message, Self.detail(outcome))
            case .failed: headline("exclamationmark.triangle", Theme.warning, outcome.message, L("Prueba otra vez o dilo de otra forma."))
            }
            Spacer(minLength: Theme.Space.s)
            if outcome.kind == .failed, !model.order.isEmpty {
                Button(L("Cambiar la orden")) { model.fill(model.order) }.buttonStyle(.secondary)
                Button(L("Reintentar")) { model.retry() }.buttonStyle(.primary)
            } else {
                if outcome.canBeKept { IconButton(L("Guardar para repetirla, con los textos que ha escrito"), symbol: "bookmark") { model.keep() } }
                Button(L("Otra cosa")) { model.reset() }.buttonStyle(.secondary)
            }
            IconButton(L("Cerrar"), symbol: "xmark") { model.close() }
        }
    }
    /// "3 pasos en 1,2 s · Lo haré al instante la próxima vez"
    static func detail(_ outcome: EstelaModel.Outcome) -> String {
        if let keeping = outcome.keeping { return keeping }
        var parts: [String] = []
        let time = PanelFormat.fine(milliseconds: outcome.milliseconds)
        if outcome.steps == 1 { parts.append(LF("1 paso en %@", time)) } else if outcome.steps > 1 { parts.append(LF("%@ pasos en %@", "\(outcome.steps)", time)) }
        if outcome.learned { parts.append(L("La próxima vez será al instante")) }
        return parts.joined(separator: " · ")
    }
    private var permission: some View {
        HStack(spacing: Theme.Space.m) {
            headline("lock", Theme.accent, L("Estela necesita el permiso de Accesibilidad"), L("Sin él, macOS no le deja pulsar ni escribir en otras apps."))
            Spacer(minLength: Theme.Space.s)
            IconButton(L("Cerrar"), symbol: "xmark") { model.close() }
            Button(L("Activar")) { Task { if await core.panels.access.request(.accessibility) == .granted { model.retry() } } }.buttonStyle(.primary)
        }
    }
    private func headline(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.reading).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty { Text(detail).font(Theme.caption).foregroundStyle(Theme.inkSoft).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Ticks only while a run is on screen.
private struct ElapsedTime: View {
    var since: Date
    var body: some View {
        TimelineView(.periodic(from: since, by: 0.1)) { Text(PanelFormat.fine(milliseconds: max(0, $0.date.timeIntervalSince(since) * 1000))).monospacedDigit() }.accessibilityHidden(true)
    }
}

/// Write it, or press the microphone and say it.
private struct EstelaField: View {
    @Bindable var model: EstelaModel
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: "cursorarrow.rays").foregroundStyle(Theme.inkSoft).frame(width: 20).accessibilityHidden(true)
            TextField(L("¿Qué hago en tu Mac?"), text: $model.text).textFieldStyle(.plain).font(Theme.reading).focused($focused).onSubmit { model.submit() }
            if model.text.allSatisfy(\.isWhitespace) { IconButton(L("Hablar"), symbol: "mic") { model.listen() } } else {
                Button { model.submit() } label: { Image(systemName: "arrow.up").fontWeight(.semibold) }.buttonStyle(.primary).help(L("Enviar")).accessibilityLabel(L("Enviar"))
            }
        }
        .frame(minHeight: 28)
        .onAppear { focused = true }
        .onChange(of: model.focus) { focused = true }
    }
}

private struct EstelaQuestion: View {
    @Bindable var model: EstelaModel
    var question: FlowQuestion
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
                Image(systemName: "questionmark.bubble").foregroundStyle(Theme.accent).frame(width: 20).accessibilityHidden(true)
                Text(question.text).font(Theme.reading).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.Space.s)
                IconButton(L("Cancelar"), symbol: "xmark") { model.answer(.cancel) }
            }
            if question.options.isEmpty {
                HStack(spacing: Theme.Space.s) {
                    TextField(L("Tu respuesta"), text: $model.text).textFieldStyle(.roundedBorder).onSubmit(send)
                    Button(L("Responder"), action: send).buttonStyle(.primary).disabled(model.text.allSatisfy(\.isWhitespace))
                }
            } else {
                Flow(spacing: Theme.Space.s) { ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in Button(option) { model.answer(.option(index)) }.buttonStyle(.secondary) } }
            }
        }
    }
    private func send() { let words = model.text.trimmingCharacters(in: .whitespacesAndNewlines); if !words.isEmpty { model.answer(.text(words)) } }
}
