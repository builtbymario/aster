import AsterKit
import Foundation
import Testing
@testable import AsterPulse

@Suite struct DayTests {
    /// Five responsibilities, 60 mails, 8 events and a person who comes and goes: what a day costs.
    @Test func aTypicalDay() async throws {
        let router = FakeRouter { request in
            let text = request.messages[0].text
            // One mail in eight matters; writing the morning summary needs the whole agent.
            let need = text.localizedCaseInsensitiveContains("resúmeme el correo") ? "work" : "tell"
            let picks = text.components(separatedBy: "\"n\":").dropFirst().compactMap { row -> String? in
                guard let n = Int(row.prefix { $0.isNumber }), row.contains("Importante") else { return nil }
                return #"{"items":[\#(n)],"importance":0.7,"deadline":null,"title":"Asunto \#(n)","summary":"Resumen","need":"\#(need)"}"#
            }
            return "{\"subjects\":[" + picks.joined(separator: ",") + "],\"notes\":null}"
        }
        let rig = Rig("2027-02-08T00:00", router: router) { $0.morningBrief = BriefTime(minute: 480); $0.eveningBrief = BriefTime(minute: 1200) }
        rig.calendar.list.withLock { $0 = (0..<8).map { SignalItem(id: "e\($0)", kind: .calendar, title: "Evento \($0)", date: at("2027-02-08T09:00").addingTimeInterval(Double($0) * 5400)) } }
        try await rig.lumi.start()
        for sentence in ["cuando llegue un correo de Ana, avísame", "vigila mi correo y mi agenda", "cada mañana a las 8:30 resúmeme el correo", "cada lunes a las 9 prepara el informe de ventas", "cuando cambie mi agenda avísame"] {
            var r = try await rig.lumi.draft(from: sentence); r.created = rig.host.now(); await rig.add(r)
        }
        for i in 0..<60 {
            // From 7:00 to 21:45, one mail each quarter of an hour.
            await rig.live(until: at("2027-02-08T07:00").addingTimeInterval(Double(i) * 900))
            await rig.receive([rig.item("m\(i)", i % 8 == 0 ? "Importante \(i)" : "Boletín \(i)", from: i % 20 == 5 ? "Ana García" : "p\(i % 12)@x.com", String(repeating: "Texto del correo. ", count: 10))])
            if i == 20 || i == 40 { rig.calendar.list.withLock { $0[7].title += " (cambio)" }; await rig.lumi.signalChanged(.calendar) }
            if i % 6 == 0 { await rig.lumi.environmentChanged() }
        }
        await rig.live(until: "2027-02-09T00:00")
        let triages = rig.router.calls.current, turns = rig.agent.turns.current.count, reads = rig.mail.reads.current + rig.calendar.reads.current
        let characters = triages.reduce(0) { $0 + $1.instructions.count + $1.messages[0].text.count }
        print("DAY wake-ups \(rig.wakeUps), source reads \(reads), triage calls \(triages.count) (≈\(characters / 4) tokens in), full turns \(turns), notifications \(rig.host.notes.count), cards \(await rig.feed.count), disk writes \(await rig.store.writes)")
        #expect(turns == 2, "The Monday report and the morning summary")
        #expect(triages.count <= 24); #expect(rig.wakeUps <= 100); #expect(rig.host.notes.count <= NotificationLevel.balanced.dailyCeiling + 2)
        #expect(rig.host.state.withLock { $0.alarmsAtOnce } == 1)
        // The night is free.
        let before = (rig.modelCalls, rig.wakeUps)
        await rig.live(until: "2027-02-09T07:00")
        #expect(rig.modelCalls == before.0); #expect(rig.wakeUps - before.1 <= 2)
        await rig.lumi.stop()
    }

    @Test func benchmarksStayInBudget() async {
        for r in await PulseBenchmark.run() { print("BENCH \(r.name): median \(r.medianMS) ms, p95 \(r.p95MS) ms, budget \(r.budgetMS ?? 0)"); #expect(r.medianMS <= (r.budgetMS ?? 0) * 10, "Debug builds are an order slower: \(r.name)") }
    }

    @Test func fiveHundredResponsibilitiesStillUseOneAlarm() async throws {
        let store = FakeStore()
        for i in 0..<500 { await store.save(Responsibility(title: "\(i)", brief: "x", trigger: .schedule(hour: i % 24, minute: i % 60, weekdays: [], timeZone: "Europe/Madrid"), created: at("2027-02-01T00:00"))) }
        let rig = Rig("2027-02-10T10:00", store: store) { $0.dailyBudget = nil }
        try await rig.lumi.start(); await rig.live(until: "2027-02-10T12:00")
        #expect(rig.host.state.withLock { $0.alarmsAtOnce } == 1); #expect((35...50).contains(rig.agent.turns.current.count))
        await rig.lumi.stop()
    }
}
