import AppKit
import AsterAgent
import AsterKit
import AsterMac
import Foundation
import Testing
@testable import AsterApp

struct PanelFormatTests {
    private let zone = TimeZone(secondsFromGMT: 0) ?? .current
    private let now = Date(timeIntervalSince1970: 1_798_718_400) // Thursday 2026-12-31 12:00 UTC

    @Test func datesAsAPersonSaysThem() {
        func moment(_ hours: Double) -> String { PanelFormat.moment(now.addingTimeInterval(hours * 3600), now: now, zone: zone) }
        #expect(moment(2.5) == "hoy a las 14:30")
        #expect(moment(20) == "mañana a las 08:00")
        #expect(moment(-24) == "ayer a las 12:00")
        #expect(moment(72) == "el domingo a las 12:00")
        #expect(PanelFormat.limit(now.addingTimeInterval(9000), now: now, zone: zone) == "las 14:30" && PanelFormat.limit(now.addingTimeInterval(72_000), now: now, zone: zone) == moment(20))
        #expect(PanelFormat.day(now.addingTimeInterval(20 * 86_400), now: now, zone: zone).hasPrefix("el 20 ene"))
    }
    @Test func onlyWhatIsNotAstersHasToBeAccepted() throws {
        func accept(_ state: SkillEntry.State?, builtIn: Bool = false, from source: String? = nil) throws -> String? {
            let skill = try Skill(parsing: "---\nname: tarifas\ndescription: Calcula tarifas\n---\nUsa la tabla.", isBuiltIn: builtIn)
            return SkillSheet.Subject(skill: skill, source: source.map { URL(filePath: $0) }, state: state).accept
        }
        #expect(try accept(nil, from: "/tmp/tarifas") == "Añadir" && accept(.on, from: "/tmp/tarifas") == "Sustituir")
        #expect(try accept(.changed) == "Activar" && accept(.off) == "Activar" && accept(.on) == nil && accept(.off, builtIn: true) == nil)
    }
    @Test func triggersInPlainLanguage() {
        #expect(PanelFormat.trigger(.schedule(hour: 8, minute: 5, weekdays: [2, 3, 4, 5, 6], timeZone: "Europe/Madrid")) == "De lunes a viernes a las 8:05")
        #expect(PanelFormat.trigger(.schedule(hour: 9, minute: 0, weekdays: [], timeZone: "Europe/Madrid")) == "Cada día a las 9:00")
        #expect(PanelFormat.trigger(.interval(5400)) == "Cada 1 h 30 min")
        #expect(PanelFormat.trigger(.signal([.mail, .calendar])) == "Cuando cambia tu calendario y llega correo")
        #expect(PanelFormat.trigger(.adaptive(minimum: 6 * 3600, maximum: 48 * 3600)) == "Lumi decide, entre 6 h y 2 días")
        #expect(PanelFormat.days([1, 2]) == "Cada lunes y domingo")
    }
    @Test func shortTimes() {
        #expect(PanelFormat.fine(milliseconds: 0.2) == "< 1 ms")
        #expect(PanelFormat.fine(milliseconds: 84.4) == "84 ms")
        #expect(PanelFormat.fine(milliseconds: 1240) == "1,2 s")
    }
}

struct ShortcutRulesTests {
    private func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> ShortcutRules.Outcome {
        ShortcutRules.read(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
    }
    @Test func acceptsWhatDoesNotGetInTheWay() throws {
        #expect(try press(49, " ", .option) == .accept(.standard))
        #expect(try press(0, "a", [.control, .option]) == .accept(HotKey(code: 0, modifiers: [.control, .option])))
        #expect(try press(122, "") == .accept(HotKey(code: 122, modifiers: [])))
    }
    @Test func escapeCancelsAndDeleteClears() throws {
        #expect(try press(53, "\u{1b}") == .cancel)
        #expect(try press(51, "\u{7f}") == .clear)
    }
    @Test func refusesKeysOfTypingAndOfOtherApps() throws {
        for (code, key, flags) in [(UInt16(0), "a", NSEvent.ModifierFlags()), (0, "a", .shift), (8, "c", .command), (6, "z", [.command, .shift])] {
            guard case .reject = try press(code, key, flags) else { Issue.record("accepted \(key)"); continue }
        }
    }
}

struct SettingTests {
    private struct Refused: LocalizedError { var errorDescription: String? { "No se pudo guardar" } }
    @Test func savesTheLastChangeOnce() async {
        var saved: [Int] = []
        let setting = Setting(delay: .zero, read: { 1 }, write: { saved.append($0) })
        await setting.load()
        setting.set(2); setting.set(3)
        await setting.settle()
        #expect(saved == [3])
    }
    @Test func goesBackWhenItCannotSave() async {
        let setting = Setting(delay: .zero, read: { 1 }, write: { _ in throw Refused() })
        await setting.load()
        setting.set(2)
        #expect(setting.value == 2)
        await setting.settle()
        #expect(setting.value == 1)
        #expect(setting.problem == "No se pudo guardar")
    }
}

struct ActivityTests {
    private var calendar: Calendar { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current; return calendar }

    @Test func groupsRunsByDay() {
        let day = Date(timeIntervalSince1970: 1_798_718_400)
        let runs = [0.0, 1, 20].map { RunRecord(feature: "flow", title: "\($0)", started: day.addingTimeInterval(-$0 * 3600)) }
        #expect(ActivityLog.group(runs, calendar: calendar).map(\.runs.count) == [2, 1])
    }
    @Test func daysWithoutUseStayInTheChart() {
        let first = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_798_718_400))
        let points = UsageModel.fill([UsageTotal(key: "2027-01-01", requests: 2, usage: TokenUsage(input: 10, output: 5), cost: 0.5)], from: first, days: 3, calendar: calendar)
        #expect(points.map(\.cost) == [0, 0.5, 0])
        #expect(points.map(\.tokens) == [0, 15, 0])
    }
    @Test func csvIsQuotedAndCannotBecomeAFormula() {
        #expect(CSV.text(header: ["a", "b"], rows: [["x, y", "di \"hola\""]]) == "a,b\r\n\"x, y\",\"di \"\"hola\"\"\"\r\n")
        #expect(CSV.field("=SUM(A1)") == "'=SUM(A1)")
        #expect(CSV.field("-1.5") == "-1.5")
    }
    @Test func theAuditPagesAndFilters() async throws {
        let model = AuditModel(reader: DemoAudit(), page: 50)
        await model.load()
        #expect(model.entries.count == 50); #expect(model.hasMore)
        await model.loadMore()
        #expect(model.entries.count == 100)
        #expect(Set(model.entries.map(\.id)).count == 100)
        model.actor = "lumi"
        await model.load()
        #expect(!model.entries.isEmpty); #expect(model.entries.allSatisfy { $0.event.actor == "lumi" })
        await model.verify()
        #expect(model.health?.isIntact == true)
    }
}

struct SettingsLogicTests {
    @Test func guessesTheVendorOfAKey() {
        #expect(KeyGuess.preset(for: " sk-ant-api03-ejemplo-de-prueba \n") == "anthropic")
        #expect(KeyGuess.preset(for: "sk-or-v1-ejemplo-de-prueba") == "openrouter")
        #expect(KeyGuess.preset(for: "sk-ant-corta") == nil)
        #expect(KeyGuess.preset(for: "sk-ant- esto es una frase cualquiera") == nil)
        #expect(KeyGuess.preset(for: "contraseña-de-otra-cosa-larga") == nil)
    }
    @Test func theWelcomeOffersWhatMostPeopleHave() async {
        let plans = await DemoConnections().plans()
        func offered(_ change: (inout ManagedPolicy) -> Void = { _ in }) -> [String] {
            var managed = ManagedPolicy(); change(&managed)
            return UsualProvider.all(plans: plans, managed: managed).map(\.id)
        }
        #expect(offered() == ["chatgpt", "anthropic", "openai", "gemini"])
        #expect(offered { $0.allowPlans = false; $0.allowedProviders = ["openai"] } == ["openai"], "Only what the company allows")
        #expect(offered { $0.allowPersonalKeys = false } == ["chatgpt"])
    }
    @Test func splitsACommandLikeATerminal() {
        #expect(CommandWords.split("npx -y  \"@empresa/mi servidor\" --name ''") == ["npx", "-y", "@empresa/mi servidor", "--name", ""])
        #expect(CommandWords.split("   ").isEmpty)
    }
    @Test func aPlanSaysWhatIsMissing() {
        #expect(DemoConnections.sample.line == "Plan de GitHub Copilot · Instalado en este Mac")
        #expect(DemoConnections.forbidden.line.hasSuffix("No se puede usar desde otras apps"))
        #expect(!DemoConnections.forbidden.isAllowed)
    }
    @Test func onlyNewToolsThatReadStartOn() {
        #expect(ToolReview.suggested(DemoConnectors.sample.toReview) == ["list_issues"])
        #expect(ToolReview.suggested([ConnectorTool(name: "a", summary: "", effect: .readExternal, previous: "otra cosa")]).isEmpty)
    }
    @Test func aSearchServiceNeedsItsKeyOrAValidAddress() {
        #expect(SearchChoice.brave.service("  ") == nil)
        #expect(SearchChoice.tavily.service("clave") == .tavily)
        #expect(SearchChoice.searxng.service("buscador") == nil)
        #expect(SearchChoice(SearchChoice.searxng.service("http://192.168.1.5:8080")) == .searxng)
        #expect(SearchChoice(nil) == .none)
    }
    @Test func theCompanysRulesAreSentences() {
        var policy = ManagedPolicy()
        #expect(policy.sentences.isEmpty)
        policy.organization = "Brisa"; policy.monthlyBudgetUSD = 40; policy.maximumAutonomy = .ask; policy.allowMacControl = false
        #expect(policy.sentences == ["El gasto máximo es de 40,00 $ al mes.", "Lumi puede llegar como mucho a «Proponer».", "Estela está apagada."])
        #expect(policy.lock(policy.monthlyBudgetUSD) == "Brisa")
        #expect(policy.lock(policy.retentionDays) == nil)
    }
}
