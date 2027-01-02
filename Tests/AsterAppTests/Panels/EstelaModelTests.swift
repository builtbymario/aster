import AsterFlow
import AsterKit
import AsterMac
import Foundation
import Testing
@testable import AsterApp

struct EstelaModelTests {
    /// Remembers what it was asked and lets the test write the events.
    private nonisolated final class Engine: EstelaRunning {
        let calls = Broadcast<String>()
        let stream: AsyncStream<FlowEvent>, feed: AsyncStream<FlowEvent>.Continuation
        init(refusal: AsterError? = nil) { self.refusal = refusal; (stream, feed) = AsyncStream.makeStream(of: FlowEvent.self) }
        func run(_ command: String, caller: ActionState) -> AsyncStream<FlowEvent> { calls.send("run " + command); return stream }
        func hear(partial text: String) async { calls.send("hear " + text) }
        func hear(final text: String) async -> AsyncStream<FlowEvent> { calls.send("final " + text); return stream }
        func stopHearing() async { calls.send("stopHearing") }
        func events() -> AsyncStream<FlowEvent> { AsyncStream { $0.finish() } }
        func answer(_ answer: FlowAnswer) { calls.send("answer") }
        func resume() { calls.send("resume") }
        func stop() { calls.send("stop") }
        let refusal: AsterError?
        func saveLastTask() async throws -> Recipe {
            if let refusal { throw refusal }
            return Recipe(pattern: "x", title: "x", steps: [])
        }
    }
    private func model(_ engine: Engine = Engine(), allowed: Bool = true) -> EstelaModel { EstelaModel(engine: engine, voice: DemoVoice(), allowed: { allowed }, frontApp: { "Notas" }) }
    private func report(_ outcome: StepOutcome) -> FlowEvent { var time = StepTiming(); time.act = 40; time.verify = 44; return .stepFinished(StepReport(number: 1, step: .wait(.time(milliseconds: 1)), title: "Pulsar", outcome: outcome, timing: time)) }
    private func finished(_ status: RunStatus, _ message: String = "Hecho") -> FlowEvent {
        let start = Date(timeIntervalSince1970: 0)
        return .finished(FlowResult(status: status, message: message, record: RunRecord(feature: "flow", title: "", status: status, started: start, ended: start.addingTimeInterval(1.5), steps: [RunStep(title: "a"), RunStep(title: "b")])))
    }

    @Test func followsARunFromStartToEnd() {
        let model = model()
        model.apply(.started(run: UUID(), command: "Abre Notas"))
        #expect(model.phase == .understanding); #expect(model.open); #expect(model.order == "Abre Notas")
        model.apply(.stepStarted(number: 1, title: "Abrir Notas"))
        #expect(model.phase == .acting(.init(number: 1, title: "Abrir Notas"))); #expect(model.app == "Notas")
        model.apply(.target(number: 1, name: "Nueva", frame: UIRect(x: 1, y: 2, width: 3, height: 4)))
        #expect(model.ring?.name == "Nueva")
        model.apply(report(.verified))
        #expect(model.lastStep == 84)
        // The model thinks about the next step while this one is on screen.
        model.apply(.thinking(round: 2))
        #expect(model.phase == .acting(.init(number: 1, title: "Abrir Notas")))
        model.apply(finished(.completed))
        #expect(model.ring == nil)
        #expect(model.phase == .finished(.init(kind: .done, message: "Hecho", steps: 2, milliseconds: 1500)))
    }
    @Test func anUnconfirmedStepIsNotShownAsASuccess() {
        let model = model()
        model.apply(.started(run: UUID(), command: "x")); model.apply(report(.unverified("nada cambió"))); model.apply(finished(.completed))
        guard case .finished(let outcome) = model.phase else { Issue.record("not finished"); return }
        #expect(outcome.unconfirmed)
        // The next run starts clean.
        model.apply(.started(run: UUID(), command: "y")); model.apply(finished(.completed))
        guard case .finished(let next) = model.phase else { Issue.record("not finished"); return }
        #expect(!next.unconfirmed)
    }
    @Test(arguments: [nil, AsterError(.unsupported, "No se puede repetir.")])
    func aTaskIsKeptOnceAndSaysWhatCameOfIt(_ refusal: AsterError?) async {
        let model = model(Engine(refusal: refusal))
        func outcome() -> EstelaModel.Outcome? { if case .finished(let outcome) = model.phase { outcome } else { nil } }
        model.apply(.started(run: UUID(), command: "x")); model.apply(finished(.completed))
        #expect(outcome()?.canBeKept == true)
        model.keep()
        #expect(await eventually { outcome()?.keeping != nil })
        #expect(outcome()?.canBeKept == false)
        if let refusal { #expect(outcome()?.keeping == refusal.localizedDescription) }
    }
    @Test func onlyWhatSurelyWorkedCanBeKept() {
        typealias Outcome = EstelaModel.Outcome
        #expect(Outcome(kind: .done, message: "", steps: 2).canBeKept)
        #expect(!Outcome(kind: .done, message: "", steps: 2, unconfirmed: true).canBeKept)
        #expect(!Outcome(kind: .done, message: "", steps: 2, learned: true).canBeKept, "It is already kept")
        #expect(!Outcome(kind: .done, message: "").canBeKept && !Outcome(kind: .failed, message: "", steps: 2).canBeKept)
    }
    @Test(arguments: [(RunStatus.completed, EstelaModel.Outcome.Kind.done), (.stopped, .stopped), (.failed, .failed), (.waitingForUser, .failed)])
    func mapsHowItEnded(_ status: RunStatus, _ kind: EstelaModel.Outcome.Kind) {
        let model = model()
        model.apply(.started(run: UUID(), command: "x")); model.apply(finished(status))
        guard case .finished(let outcome) = model.phase else { Issue.record("not finished"); return }
        #expect(outcome.kind == kind)
    }
    @Test func whatNeedsThePersonBringsTheBarBackAndHidesTheRing() {
        let events: [FlowEvent] = [.question(FlowQuestion(text: "¿Cuál?", options: ["a"])), .waitingApproval(ApprovalRequest(title: "Enviar", detail: "", tool: "mail.send", effect: .irreversible, reason: "", canRemember: false)), .handOff(reason: "Escribe tu contraseña"), .paused]
        for event in events {
            let model = model()
            model.apply(.started(run: UUID(), command: "x"))
            model.apply(.target(number: 1, name: "n", frame: UIRect(x: 0, y: 0, width: 1, height: 1)))
            model.collapsed = true
            model.apply(event)
            #expect(model.needsPerson); #expect(!model.collapsed); #expect(model.ring == nil); #expect(model.announcement != nil)
        }
    }
    @Test func theSameEndDoesNotComeBackAfterClosing() {
        let model = model(), end = finished(.completed)
        model.apply(.started(run: UUID(), command: "x")); model.apply(end)
        model.close()
        model.apply(end)
        #expect(model.phase == .idle)
    }
    @Test func escapeGoesOneStepBack() {
        let model = model()
        model.open = true; model.text = "hola"
        #expect(model.escape() == .clear); #expect(model.text.isEmpty); #expect(model.open)
        #expect(model.escape() == .close); #expect(!model.open)
    }
    @Test func aRunNeedsEscapeTwiceWithinASecond() {
        let model = model(), start = Date(timeIntervalSince1970: 100)
        model.apply(.started(run: UUID(), command: "x"))
        #expect(model.escape(now: start) == .hint); #expect(model.escapeHint)
        #expect(model.escape(now: start.addingTimeInterval(1.5)) == .hint)
        #expect(model.escape(now: start.addingTimeInterval(2)) == .stop); #expect(!model.escapeHint)
    }
    @Test func withoutPermissionNothingRuns() async {
        let engine = Engine(), model = model(engine, allowed: false)
        model.text = "Abre Notas"
        model.submit()
        while model.phase == .understanding { await Task.yield() }
        #expect(model.phase == .needsPermission)
        #expect(model.order == "Abre Notas")
    }
    @Test func submittingRunsTheWords() async {
        let engine = Engine(), model = model(engine)
        var calls = engine.calls.stream().makeAsyncIterator()
        model.text = "  Abre Notas "
        model.submit()
        #expect(model.phase == .understanding); #expect(model.text.isEmpty)
        #expect(await calls.next() == "run Abre Notas")
    }
    @Test func speechIsReadWhileItArrivesAndSentAtTheEnd() async {
        let engine = Engine(), model = model(engine)
        var calls = engine.calls.stream().makeAsyncIterator()
        model.listen()
        #expect(model.phase == .listening)
        #expect(await calls.next() == "hear Crea una nota con lo que hablamos")
        #expect(await calls.next() == "final Crea una nota con lo que hablamos")
        #expect(model.phase == .understanding)
    }
}

struct EstelaGeometryTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let size = CGSize(width: 616, height: 116)

    @Test func startsCentredInTheLowerThird() {
        let frame = EstelaBarPlacement().frame(for: size, in: screen, margin: 28)
        #expect(frame.midX == 720)
        #expect(frame.minY + 28 == 144)
        #expect(frame.maxY < 300)
    }
    @Test func neverLeavesTheScreen() {
        var corner = EstelaBarPlacement(); corner.x = 1; corner.y = 1
        let bar = corner.frame(for: size, in: screen, margin: 28).insetBy(dx: 28, dy: 28)
        #expect(screen.contains(bar))
        let other = CGRect(x: -1920, y: 200, width: 1920, height: 1055)
        #expect(other.contains(corner.frame(for: size, in: other, margin: 28).insetBy(dx: 28, dy: 28)))
    }
    @Test func remembersWhereItWasLeft() {
        let frame = CGRect(x: 100, y: 300, width: 616, height: 116)
        #expect(EstelaBarPlacement(frame: frame, in: screen, margin: 28).frame(for: size, in: screen, margin: 28) == frame)
    }
    @Test func theRingUsesTheCoordinatesOfItsScreen() {
        #expect(RingGeometry.local(CGRect(x: 100, y: 800, width: 50, height: 20), in: screen) == CGRect(x: 96, y: 76, width: 58, height: 28))
        #expect(RingGeometry.local(CGRect(x: -100, y: 800, width: 50, height: 20), in: screen) == nil)
        #expect(RingGeometry.labelGoesAbove(CGRect(x: 0, y: 860, width: 10, height: 30), height: 900))
        #expect(!RingGeometry.labelGoesAbove(CGRect(x: 0, y: 100, width: 10, height: 30), height: 900))
    }
}
