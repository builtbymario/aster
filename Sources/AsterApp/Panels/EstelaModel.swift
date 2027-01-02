import AppKit
import AsterFlow
import AsterKit
import AsterMac
import Observation

/// What Estela's bar shows. The engine's events go in, one phase at a time comes out.
@Observable final class EstelaModel {
    nonisolated struct Step: Hashable, Sendable { var number: Int; var title: String }
    nonisolated struct Ring: Hashable, Sendable { var name: String; var frame: UIRect }
    nonisolated struct Outcome: Hashable, Sendable {
        enum Kind: Hashable, Sendable { case done, stopped, failed }
        var kind: Kind
        var message: String
        var steps = 0
        var milliseconds = 0.0
        /// A step the app accepted without anything on screen confirming it.
        var unconfirmed = false
        var learned = false
        /// What came of keeping it: that it is kept, or why it cannot be.
        var keeping: String?
        /// Something that worked and that the next time would need thinking again.
        var canBeKept: Bool { kind == .done && steps > 0 && !unconfirmed && !learned && keeping == nil }
    }
    nonisolated enum Phase: Hashable, Sendable {
        case idle, listening, understanding
        case acting(Step)
        case question(FlowQuestion)
        case approval(ApprovalRequest)
        /// The person has to do this step.
        case handOff(String)
        /// The person took the mouse or the keyboard.
        case paused
        case finished(Outcome)
        /// Without this permission nothing can start.
        case needsPermission
    }

    private(set) var phase = Phase.idle
    /// What the person is writing or saying.
    var text = ""
    private(set) var level = 0.0
    /// The order being carried out.
    private(set) var order = ""
    private(set) var app = ""
    private(set) var note = ""
    /// Milliseconds of the last finished step.
    private(set) var lastStep: Double?
    private(set) var started: Date?
    /// The control about to be touched.
    private(set) var ring: Ring?
    var open = false
    var collapsed = false
    /// Asks the field to take the keyboard.
    private(set) var focus = 0
    /// The first Esc during a run asks for the second.
    private(set) var escapeHint = false

    @ObservationIgnored private let engine: any EstelaRunning
    @ObservationIgnored private let voice: any VoiceControlling
    @ObservationIgnored private let frontApp: @MainActor () -> String
    /// false while macOS does not let Aster touch other apps.
    @ObservationIgnored private let allowed: @MainActor () async -> Bool
    @ObservationIgnored private let watchEscape: (@escaping @Sendable () -> Void) -> AnyObject?
    /// Keeps the stream of the run started here: letting go of it would stop the run.
    @ObservationIgnored private var own: Task<Void, Never>?
    @ObservationIgnored private var hearing: Task<Void, Never>?
    @ObservationIgnored private var escapeWatch: AnyObject?
    @ObservationIgnored private var lastEscape: Date?
    @ObservationIgnored private var unconfirmed = false
    @ObservationIgnored private var learned = false
    /// The end of a run arrives twice when it was started here: by its own stream and by the shared one.
    @ObservationIgnored private var ended: UUID?

    init(engine: any EstelaRunning, voice: any VoiceControlling, allowed: @escaping @MainActor () async -> Bool = { true }, frontApp: @escaping @MainActor () -> String = { NSWorkspace.shared.frontmostApplication?.localizedName ?? "" },
         watchEscape: @escaping (@escaping @Sendable () -> Void) -> AnyObject? = { _ in nil }) {
        self.engine = engine; self.voice = voice; self.allowed = allowed; self.frontApp = frontApp; self.watchEscape = watchEscape
    }

    /// Between an order and its end.
    var isRunning: Bool {
        switch phase { case .understanding, .acting, .question, .approval, .handOff, .paused: true; case .idle, .listening, .finished, .needsPermission: false }
    }
    var needsPerson: Bool { switch phase { case .question, .approval, .handOff, .paused: true; default: false } }

    /// Follows the runs that start elsewhere, a chat for example, until the task is cancelled. Costs nothing while there are none.
    func follow() async { for await event in engine.events() where own == nil { apply(event) } }
    private func carry(_ start: @escaping @MainActor () async -> AsyncStream<FlowEvent>) {
        own?.cancel()
        own = Task {
            if await !allowed() { enter(.needsPermission) } else {
                for await event in await start() { if Task.isCancelled { return }; apply(event) }
            }
            if !Task.isCancelled { own = nil }
        }
    }

    func apply(_ event: FlowEvent) {
        switch event {
        case .started(_, let command):
            // While the person still speaks, the first steps may already run: the bar keeps showing the words.
            let listening = phase == .listening
            order = command; if !listening { text = "" }; note = ""; ring = nil; lastStep = nil; unconfirmed = false; learned = false; escapeHint = false
            started = Date(); app = frontApp(); open = true
            if !listening { enter(.understanding) }
            escapeWatch = watchEscape { [weak self] in Task { @MainActor in self?.stop() } }
        case .understood, .usage: break
        case .thinking: if case .acting = phase { break }; enter(.understanding)
        case .stepStarted(let number, let title): app = frontApp(); enter(.acting(Step(number: number, title: title)))
        case .target(_, let name, let frame): app = frontApp(); ring = Ring(name: name, frame: frame)
        case .stepFinished(let report):
            lastStep = report.timing.total; app = frontApp()
            if case .unverified = report.outcome { unconfirmed = true }
        case .say(let sentence): note = sentence
        case .question(let question): text = ""; enter(.question(question))
        case .waitingApproval(let request): enter(.approval(request))
        case .handOff(let reason): enter(.handOff(reason))
        case .paused: enter(.paused)
        case .resumed: enter(.understanding)
        case .learned: learned = true
        case .finished(let result): finish(result)
        }
    }
    private func finish(_ result: FlowResult) {
        guard ended != result.record.id else { return }
        ended = result.record.id
        let kind: Outcome.Kind = switch result.status { case .completed: .done; case .stopped: .stopped; default: .failed }
        let time = result.record.ended.map { $0.timeIntervalSince(result.record.started) * 1000 } ?? started.map { Date().timeIntervalSince($0) * 1000 } ?? 0
        ring = nil; escapeWatch = nil; escapeHint = false; started = nil
        enter(.finished(Outcome(kind: kind, message: result.message, steps: result.record.steps.count, milliseconds: time, unconfirmed: unconfirmed, learned: learned)))
    }
    private func enter(_ new: Phase) {
        guard phase != new else { return }
        phase = new
        if needsPerson { ring = nil; collapsed = false }
        if case .finished = new { collapsed = false }
    }

    // MARK: What the person does

    func submit() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isRunning else { return }
        order = words; text = ""
        enter(.understanding)
        carry { [engine] in engine.run(words, caller: ActionState(feature: "flow", request: words)) }
    }
    func retry() { text = order; phase = .idle; submit() }
    func requestFocus() { focus += 1 }
    /// Puts a sentence of the person in the field without sending it.
    func fill(_ words: String) { if !isRunning { phase = .idle; text = words } }
    func answer(_ answer: FlowAnswer) { enter(.understanding); text = ""; engine.answer(answer) }
    func resume() { enter(.understanding); engine.resume() }
    func stop() { engine.stop() }
    /// Keeps the task that has just ended, with its texts.
    func keep() {
        guard case .finished(let outcome) = phase, outcome.canBeKept else { return }
        Task {
            var result = outcome
            do { _ = try await engine.saveLastTask(); result.keeping = L("Guardada en este Mac. Pídela con la misma frase.") } catch { result.keeping = error.localizedDescription }
            // The person may have asked for something else meanwhile.
            if phase == .finished(outcome) { phase = .finished(result) }
        }
    }

    /// `holding` lasts until the key goes up; otherwise a pause ends it.
    func listen(holding: Bool = false) {
        guard !isRunning, phase != .listening else { return }
        text = ""; level = 0
        enter(.listening)
        hearing = Task {
            do {
                for try await update in voice.listen(holding: holding) {
                    guard !Task.isCancelled else { return }
                    switch update {
                    case .preparing, .listening: break
                    case .level(let value): level = Double(value)
                    case .text(let words):
                        guard words != text else { break }
                        text = words
                        // Estela reads along: the safe first steps are done before the sentence ends.
                        await engine.hear(partial: words)
                    case .finished(let words):
                        guard phase == .listening || isRunning else { break }
                        order = words; text = ""
                        enter(.understanding)
                        carry { [engine] in await engine.hear(final: words) }
                    }
                }
                // Nobody spoke.
                if phase == .listening { phase = .idle; await engine.stopHearing() }
            } catch {
                await engine.stopHearing()
                if phase == .listening { enter(.finished(Outcome(kind: .failed, message: error.localizedDescription))) }
            }
        }
    }
    /// Letting the key go, or pressing the microphone again: what was heard is sent.
    func endListening() { voice.finish() }
    func cancelListening() {
        hearing?.cancel(); hearing = nil; voice.cancel()
        Task { await engine.stopHearing() }
        text = ""; phase = .idle
    }

    enum EscapeEffect: Equatable { case close, clear, hint, stop, cancelListening }
    /// Esc goes one step back; during a run it takes two within a second to stop everything.
    @discardableResult func escape(now: Date = Date()) -> EscapeEffect {
        if phase == .listening { cancelListening(); return .cancelListening }
        if isRunning {
            if let last = lastEscape, now.timeIntervalSince(last) <= 1 { lastEscape = nil; escapeHint = false; stop(); return .stop }
            lastEscape = now; escapeHint = true
            return .hint
        }
        if !text.isEmpty { text = ""; return .clear }
        close()
        return .close
    }
    func close() { open = false; if !isRunning { phase = .idle; text = "" } }
    /// Back to the empty field after a result.
    func reset() { if !isRunning { phase = .idle; note = "" } }

    /// What VoiceOver says when the phase changes; nil when there is nothing new to say.
    var announcement: String? {
        switch phase {
        case .idle, .understanding: nil
        case .listening: L("Escuchando")
        case .acting(let step): step.title
        case .question(let question): question.text
        case .approval(let request): LF("Estela pregunta: %@", request.title)
        case .handOff(let reason): LF("Te toca a ti: %@", reason)
        case .paused: L("Has tomado el control. Estela espera.")
        case .finished(let outcome): outcome.message
        case .needsPermission: L("Estela necesita el permiso de Accesibilidad.")
        }
    }
}
