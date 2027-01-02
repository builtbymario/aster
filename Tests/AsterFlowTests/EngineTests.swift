import AsterKit
import AsterPolicy
import Foundation
import Testing
@testable import AsterFlow

/// Lets everything through, to see what Estela refuses on its own.
struct OpenGate: PolicyGate {
    func managed() async -> ManagedPolicy { .init() }
    func review(_ tool: ToolSpec, arguments: JSONValue, state: ActionState) async -> Verdict { .allow }
    func review(_ step: ControlStep, state: ActionState) -> Verdict { .allow }
    func remember(_ request: ApprovalRequest) async {}
    func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) async -> String? { nil }
    func redact(_ text: String) async -> Redaction { Redaction(text: text) }
}

private func presses(_ actions: [DriverAction]) -> Int { actions.filter { if case .press = $0 { true } else if case .click = $0 { true } else { false } }.count }

@Suite struct EngineTests {
    @Test func eventsTellTheWholeStory() async {
        let stage = await Stage()
        let run = await stage.run("abre Safari y ve a tienda.example")
        guard case .started(_, let command)? = run.events.first else { Issue.record("no start"); return }
        #expect(command == "abre Safari y ve a tienda.example")
        #expect(run.sources == [.reflex])
        #expect(run.reports.map(\.title) == ["Abrir Safari", "Ir a tienda.example"])
        #expect(run.reports.allSatisfy { $0.outcome == .verified })
        #expect(run.result?.record.steps.count == 2 && run.result?.record.feature == "flow")
    }

    @Test(arguments: ["pulsa 7 por 8 igual", "pulsa AC y pulsa 7 por 8 igual"]) func aSumIsPressedKeyByKey(_ command: String) async {
        let stage = await Stage(front: "Calculadora")
        let run = await stage.run(command)
        #expect(run.status == .completed); #expect(run.state.display == "56")
        #expect(run.reports.suffix(4).map(\.title) == ["Pulsar «7»", "Pulsar «×»", "Pulsar «8»", "Pulsar «=»"])
    }
    @Test func aSumWaitsForTheCalculatorToOpen() async {
        let stage = await Stage(front: "Notas")
        let run = await stage.run("abre la calculadora y pulsa 7 por 8 igual")
        #expect(run.status == .completed); #expect(run.state.display == "56")
    }
    @Test func anAppThatComesToTheFrontUnannouncedIsNoticedSoon() async {
        let stage = await Stage(front: "Notas", options: .init(launch: .milliseconds(600)))
        stage.driver.isSilent.withLock { $0 = true }
        let run = await stage.run("abre la calculadora")
        #expect(run.status == .completed); #expect(run.reports.allSatisfy { $0.outcome == .verified })
        #expect(stage.clock.now() < .seconds(1))
    }
    @Test func aWindowStillBeingReadIsReadToTheEnd() async {
        let stage = await Stage(front: "Calculadora")
        stage.driver.reading.withLock { $0 = (step: 4, limit: .max, seen: 0) }
        let run = await stage.run("pulsa 7 por 8 igual")
        #expect(run.status == .completed); #expect(run.state.display == "56")
    }
    @Test func aWindowTooBigToReadWholeIsNotWaitedFor() async {
        let stage = await Stage(front: "Calculadora")
        stage.driver.reading.withLock { $0 = (step: 4, limit: 8, seen: 0) }
        #expect(await stage.run("pulsa 7 por 8 igual").status == .failed)
    }
    @Test func aDeafLinkIsFollowedAnotherWay() async {
        let stage = await Stage(visit: "https://noticias.example")
        await stage.desktop.add(.deaf("Noticia 2"))
        let run = await stage.run("pulsa noticia 2")
        #expect(run.state.url == "https://articulo.example/story2")
        #expect(run.reports.first?.outcome == .verified)
    }
    @Test func aControlThatRefusesIsPressedAnotherWay() async {
        let stage = await Stage()
        await stage.desktop.add(.refuses("Nueva nota"))
        #expect(await stage.run("pulsa nueva nota").state.notes.count == 3)
    }
    @Test func aFieldThatFakesItsValueIsTyped() async {
        let stage = await Stage(visit: "https://app.example")
        await stage.desktop.add(.fakesValues)
        #expect(await stage.run("type Acme in workspace name and press save").state.workspace == "Acme")
    }
    /// Pressing twice could send twice: without proof it says so instead of trying again.
    @Test(arguments: [("Borrar cuenta", "https://noticias.example"), ("Atrás", "https://tienda.example")]) func buttonsAreNeverPressedTwice(_ name: String, at page: String) async {
        let stage = await Stage(visit: page, approver: Approver(.allowOnce))
        await stage.desktop.add(.deaf(name))
        let run = await stage.run("pulsa " + name)
        #expect(presses(await stage.desktop.performed) == 1)
        guard case .unverified? = run.reports.first?.outcome else { Issue.record("\(run.reports)"); return }
        #expect(run.result?.message.contains("no he podido comprobar") == true)
    }

    @Test func passwordsAreForThePerson() async {
        let stage = await Stage(visit: "https://banco.example", gate: OpenGate())
        let run = await stage.run("escribe 1234 en contraseña") { event, engine in if case .handOff = event { engine.resume() } }
        #expect(run.reports.first?.outcome == .handedOff)
        #expect(run.events.contains(.resumed))
        #expect(await stage.desktop.performed.isEmpty)
    }
    @Test func asksBeforeEveryChangeWhenThePersonWantsIt() async {
        let stage = await Stage(front: "Mail", approver: Approver(.deny), configuration: FlowConfiguration(asksFirst: true))
        let run = await stage.run("pulsa nuevo mensaje")
        #expect(stage.approver.requests.current.map(\.canRemember) == [false])
        #expect(run.status == .stopped)
        #expect(await stage.desktop.performed.isEmpty)
        // The choice applies to the next command, without making the engine again.
        stage.engine.update(FlowConfiguration())
        #expect(await stage.run("pulsa nuevo mensaje").status == .completed)
        #expect(stage.approver.requests.current.count == 1)
    }
    @Test func approvalShowsEverythingAndTheAuditNothingTyped() async throws {
        let stage = await Stage(front: "Mail", approver: Approver(.allowOnce))
        let run = await stage.run("pulsa nuevo mensaje, escribe secretísimo en asunto y pulsa enviar")
        #expect(run.state.sent.first?["subject"] == "secretísimo")
        let request = try #require(stage.approver.requests.current.first)
        #expect(request.title == "Pulsar «Enviar»" && request.detail.contains("Mail") && request.effect == .irreversible && !request.canRemember)
        let audit = stage.audit.events.current
        #expect(audit.count == 3 && audit.allSatisfy { $0.action == "flow.step" && $0.outcome == "ok" })
        #expect(!"\(audit)".contains("secretísimo") && !"\(run.result?.record.steps ?? [])".contains("secretísimo"))
    }
    @Test func aScreenThatChangedWhileDecidingIsNotTouched() async {
        let desktop = Locked<SimulatedDesktop?>(nil)
        let stage = await Stage(visit: "https://noticias.example", approver: Approver { _ in await desktop.current?.visit("https://tienda.example"); return .allowOnce })
        desktop.withLock { $0 = stage.desktop }
        let run = await stage.run("pulsa borrar cuenta")
        #expect(run.status == .failed && !run.state.accountDeleted)
        #expect(await stage.desktop.performed.isEmpty)
    }

    @Test func stopEndsTheRunAtOnce() async {
        let stage = await Stage(front: "Calculadora", options: .init(latency: .milliseconds(5), reaction: .milliseconds(50)))
        stage.driver.hook.withLock { $0 = { [engine = stage.engine] in if $0 == 2 { engine.stop() } } }
        let run = await stage.run("pulsa 7, pulsa 8, pulsa 9 y pulsa 4")
        #expect(run.status == .stopped)
        #expect(presses(await stage.desktop.performed) == 2)
        if case .finished? = run.events.last {} else { Issue.record("no end") }
    }
    @Test func stopAlsoEndsAWaitForThePerson() async {
        let stage = await Stage(visit: "https://noticias.example", approver: Approver { _ in try? await Task.sleep(for: .seconds(60)); return .allowOnce })
        let run = await stage.run("pulsa borrar cuenta") { event, engine in if case .waitingApproval = event { engine.stop() } }
        #expect(run.status == .stopped && !run.state.accountDeleted)
    }
    /// The hand on the mouse wins; what was going to be done waits, and what was done is not repeated.
    @Test func thePersonTakesOverAndGivesBack() async {
        let stage = await Stage(front: "Calculadora", options: .init(reaction: .milliseconds(80)))
        stage.takeOver(during: 1)
        let run = await stage.run("pulsa 7, pulsa 8 y pulsa 9") { event, engine in if case .paused = event { engine.resume() } }
        #expect(run.events.contains(.paused) && run.events.contains(.resumed))
        #expect(run.status == .completed && run.state.display == "789")
        #expect(presses(await stage.desktop.performed) == 3)
    }
    @Test func aNewCommandReplacesTheOldOne() async {
        let stage = await Stage(visit: "https://tienda.example")
        let first = stage.engine.run("pulsa añadir al carrito")
        for await event in first { if case .question = event { break } }
        let second = await stage.run("abre Mail")
        #expect(second.status == .completed && second.state.front == "Mail" && second.state.cart.isEmpty)
    }
    @Test func someoneElsesRequestIsTreatedAsExposed() async {
        let stage = await Stage(visit: "https://noticias.example", gate: OpenGate())
        let run = await stage.run("pulsa borrar cuenta", caller: ActionState(feature: "flow", exposed: true, request: "léeme las noticias"))
        #expect(run.status == .stopped && !run.state.accountDeleted && stage.approver.requests.current.count == 1)
    }
}

@Suite struct SpeechTests {
    @Test func safeStepsStartBeforeTheSentenceEndsAndNeverTwice() async {
        let stage = await Stage()
        for partial in ["abre", "abre Sa", "abre Safari", "abre Safari y", "abre Safari y ve", "abre Safari y ve a tienda.example"] { await stage.engine.hear(partial: partial) }
        while await stage.desktop.performed.isEmpty { await Task.yield() }
        #expect(await stage.desktop.performed == [.openApp("com.apple.Safari")])
        let run = await stage.collect(stage.engine.hear(final: "Abre Safari y ve a tienda.example."))
        #expect(await stage.desktop.performed.count == 2)
        #expect(run.state.url == "https://tienda.example" && run.status == .completed)
    }
    @Test func nothingWithEffectsStartsEarly() async {
        let stage = await Stage(visit: "https://noticias.example")
        await stage.engine.hear(partial: "pulsa borrar cuenta y")
        await stage.engine.hear(partial: "pulsa borrar cuenta y abre Mail")
        for _ in 0..<200 { await Task.yield() }
        #expect(await stage.desktop.performed.isEmpty)
        await stage.engine.stopHearing()
    }
    @Test func aSpokenStopIsNotATask() async {
        let stage = await Stage(visit: "https://tienda.example")
        let run = await stage.run("pulsa añadir al carrito") { event, engine in if case .question = event { await engine.hear(partial: "para") ; _ = await engine.hear(final: "para") } }
        #expect(run.state.cart.isEmpty && run.status != .completed)
    }
    @Test func aQuestionIsAnsweredByVoice() async {
        let stage = await Stage(visit: "https://tienda.example")
        let run = await stage.run("pulsa añadir al carrito") { event, engine in if case .question = event { _ = await engine.hear(final: "el del monitor") } }
        #expect(run.questions.first?.options == ["Auriculares", "Teclado", "Ratón", "Monitor"])
        #expect(run.state.cart == ["Monitor"])
    }
}
