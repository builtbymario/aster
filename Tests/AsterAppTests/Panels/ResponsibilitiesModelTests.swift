import AsterKit
import AsterPulse
import Foundation
import Testing
@testable import AsterApp

struct ResponsibilitiesModelTests {
    private func model(_ items: [Responsibility]) async throws -> (ResponsibilitiesModel, PreviewStore) {
        let store = PreviewStore()
        for item in items { await store.save(item) }
        let model = ResponsibilitiesModel(store: store, lumi: DemoLumi(store: store), delay: .zero)
        await model.reload()
        return (model, store)
    }
    private func item(_ title: String, age: TimeInterval = 0) -> Responsibility { Responsibility(title: title, brief: title, trigger: .interval(3600), created: Date(timeIntervalSince1970: 1_000_000 - age)) }

    @Test func selectsTheNewestAndKeepsTheSelection() async throws {
        let (model, store) = try await model([item("Vieja", age: 100), item("Nueva")])
        #expect(model.items.map(\.title) == ["Nueva", "Vieja"])
        #expect(model.selected?.title == "Nueva")
        model.selection = model.items[1].id
        await store.save(item("Otra", age: -100))
        await model.reload()
        #expect(model.selected?.title == "Vieja")
    }
    @Test func savesAnEditAndKeepsWhatLumiWrote() async throws {
        let first = item("Facturas")
        let (model, store) = try await model([first])
        model.edit(first.id) { $0.brief = "Mira las facturas" }
        var ran = first; ran.lastRun = Date(timeIntervalSince1970: 2_000_000)
        await store.save(ran)
        await model.settle()
        let saved = try #require(try await store.responsibilities().first)
        #expect(saved.brief == "Mira las facturas")
        #expect(saved.lastRun == ran.lastRun)
    }
    @Test func aNewRuleForgetsThePlannedTime() {
        var stored = item("A"); stored.nextRun = Date(timeIntervalSince1970: 3_000_000)
        var edited = stored; edited.title = "B"
        #expect(ResponsibilitiesModel.merge(edited: edited, into: stored).nextRun == stored.nextRun)
        edited.trigger = .interval(60)
        #expect(ResponsibilitiesModel.merge(edited: edited, into: stored).nextRun == nil)
    }
    @Test func whatTheHubSaysStaysUntilThePersonBringsItBack() {
        var stored = item("Plazos"); stored.hub = true; stored.problem = "La página no responde."
        var edited = stored; edited.title = "Obras"; edited.problem = nil
        #expect(ResponsibilitiesModel.merge(edited: edited, into: stored).problem == stored.problem)
        stored.hub = nil; stored.enabled = false
        #expect(ResponsibilitiesModel.merge(edited: stored, into: stored).problem == stored.problem)
        edited = stored; edited.enabled = true
        #expect(ResponsibilitiesModel.merge(edited: edited, into: stored).problem == nil, "Resuming it here is the answer")
    }
    @Test func theHubOnlyTakesWhatItCanDo() {
        var mail = Responsibility(title: "A", brief: "Mira mi correo", trigger: .signal([.mail]), route: .automatic(.deep))
        #expect(!mail.namesPage)
        mail.move(toHub: true)
        #expect(mail.hub == true && mail.route == nil && TriggerKind(mail.trigger) == .adaptive)
        mail.move(toHub: false)
        #expect(mail.hub == nil)
        var page = Responsibility(title: "B", brief: "Plazos en HTTPS://web.example/obras.", trigger: .interval(3600))
        page.move(toHub: true)
        #expect(page.namesPage && page.trigger == .interval(3600))
        page.brief = "Plazos en https:// y ya"
        #expect(!page.namesPage)
    }
    @Test func deletingCanBeUndoneUntilItIsConfirmed() async throws {
        let first = item("Facturas"), second = item("Correos", age: 10)
        let (model, store) = try await model([first, second])
        model.delete(first.id, regret: .seconds(60))
        #expect(model.items.map(\.id) == [second.id])
        #expect(model.selection == second.id)
        #expect(try await store.responsibilities().count == 2)
        await model.undoDeletion(first.id)
        #expect(model.items.count == 2)
        #expect(model.selection == first.id)
        #expect(model.deleted == nil)
    }
    @Test func runningKeepsTheHistoryOfTheSelectedOne() async throws {
        let first = item("Facturas")
        let (model, _) = try await model([first])
        await model.run(first.id)
        #expect(model.history.count == 1)
        #expect(model.starting.isEmpty)
        await model.run(UUID())
        #expect(model.problem != nil)
    }
    @Test func pausingChangesTheState() async throws {
        let (model, _) = try await model([])
        await model.setPaused(true)
        #expect(model.status?.phase == .paused)
        await model.setPaused(false)
        #expect(model.status?.phase == .resting)
    }
    @Test func triggerKindsRoundTrip() {
        for kind in TriggerKind.allCases { #expect(TriggerKind(kind.trigger()) == kind) }
    }
}

struct LumiStatusTests {
    private let zone = TimeZone(secondsFromGMT: 0) ?? .current
    private let now = Date(timeIntervalSince1970: 1_798_718_400) // 2026-12-31 12:00 UTC

    @Test func saysUntilWhenItSleeps() {
        #expect(LumiStatus(phase: .resting, nextWake: now.addingTimeInterval(9000)).sentence(now: now, zone: zone) == "Lumi duerme hasta las 14:30")
        #expect(LumiStatus(phase: .resting).sentence(now: now, zone: zone) == "Lumi espera a que cambie algo")
    }
    @Test func saysWhyItIsStopped() {
        #expect(LumiStatus(phase: .paused, pausedUntil: now.addingTimeInterval(86_400)).sentence(now: now, zone: zone) == "En pausa hasta mañana a las 12:00")
        #expect(LumiStatus(phase: .blocked, organization: "Brisa").sentence(now: now, zone: zone) == "Brisa no permite usar Lumi")
    }
    @Test func saysWhatItSpent() {
        #expect(LumiStatus(phase: .resting, spentToday: 0.12, dailyBudget: 1).spending == "0,12 $ de 1,00 $ hoy")
        #expect(LumiStatus(phase: .resting, spentToday: 0.12).spending == "0,12 $ hoy")
    }
}
