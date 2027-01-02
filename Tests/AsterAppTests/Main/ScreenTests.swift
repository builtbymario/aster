import AsterKit
import Foundation
import Testing
@testable import AsterApp

@Suite struct FormatTests {
    @Test func numbersReadNaturally() {
        #expect(Format.duration(milliseconds: 1234) == Format.number(1.2, digits: 1) + " s")
        #expect(Format.duration(milliseconds: 92_000) == "1 min 32 s" && Format.duration(milliseconds: 120_000) == "2 min")
        #expect(Format.duration(milliseconds: 59_900) == "1 min")
        #expect(Format.tokens(200_000) == "200 k" && Format.tokens(1_000_000) == "1 M" && Format.tokens(1_048_576) == "1 M")
        #expect(Format.money(0.001).hasPrefix("<") && Format.money(0) == Format.number(0, digits: 2) + " $")
        #expect(Format.price(3) == "3 $" && Format.price(0.5) == Format.number(0.5, digits: 2) + " $")
        #expect(Format.bytes(400) == "400 B" && Format.bytes(2_000_000) == Format.number(2, digits: 1) + " MB")
    }
    @Test func datesAreRelativeOnlyWhileUseful() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Madrid"))
        let now = Date(timeIntervalSince1970: 1_798_700_400) // 31 Dec 2026, 10:00 in Madrid
        #expect(Format.ago(now.addingTimeInterval(-20), now: now, calendar: calendar) == L("ahora"))
        #expect(Format.ago(now.addingTimeInterval(-300), now: now, calendar: calendar) == LF("hace %@ min", "5"))
        #expect(Format.ago(now.addingTimeInterval(-7200), now: now, calendar: calendar) == LF("hace %@ h", "2"))
        #expect(Format.ago(now.addingTimeInterval(-20 * 3600), now: now, calendar: calendar) == L("ayer"))
        #expect(Format.ago(now.addingTimeInterval(-72 * 3600), now: now, calendar: calendar).contains("28"))
    }
}

@Suite struct ScreenModelTests {
    @Test func theModelMenuListsEachChoiceOnce() {
        let connections = PreviewData.connections, first = connections[0].models[0]
        let all = ModelMenu(connections, query: "", favourites: [first.ref])
        #expect(all.tiers == ModelTier.allCases && all.favourites == [first])
        #expect(all.routes.count == ModelTier.allCases.count + connections.flatMap(\.models).count)
        #expect(Set(all.routes).count == all.routes.count)
        let some = ModelMenu(connections, query: first.name, favourites: [first.ref])
        #expect(some.favourites.isEmpty && some.routes.first == .exact(first.ref))
        #expect(ModelMenu(connections, query: "zzzz", favourites: []).routes.isEmpty)
    }
    @Test func theAgendaKeepsWhatIsLeftOfToday() {
        let now = Date(timeIntervalSince1970: 1_798_700_400)
        let events = [AgendaItem(id: "past", title: "a", start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-3600)), AgendaItem(id: "now", title: "b", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600)),
                      AgendaItem(id: "all", title: "c", start: now.addingTimeInterval(-9000), allDay: true), AgendaItem(id: "far", title: "d", start: now.addingTimeInterval(3 * 86_400))]
        let late = TaskItem(title: "late", due: now.addingTimeInterval(-86_400)), done = TaskItem(title: "done", due: now, done: true), loose = TaskItem(title: "loose")
        #expect(AgendaEntry.today(events: events, tasks: [late, done, loose], now: now).map(\.title) == ["c", "late", "b"])
    }
    @Test func severalToolsBecomeOneSentence() {
        func line(_ title: String, _ status: RunStatus = .completed, _ time: Double? = nil) -> TranscriptRow.ToolLine { .init(id: title, title: title, status: status, milliseconds: time) }
        #expect(ToolGroup([line("A", .completed, 300)]).title == "A")
        #expect(ToolGroup([line("A", .completed, 300), line("B", .failed, 900), line("C")]).milliseconds == 900)
        #expect(ToolGroup([line("A"), line("B")]).title == LF("%@ y 1 paso más", "A"))
        let running = ToolGroup([line("A"), line("B", .running)])
        #expect(running.isRunning && running.title == "B" && running.milliseconds == nil)
    }
    @Test func excerptsMarkTheMatches() {
        let pieces = Excerpt.pieces("el «hotel» y\notro «hotel»")
        #expect(pieces.map(\.text) == ["el ", "hotel", " y otro ", "hotel"] && pieces.map(\.match) == [false, true, false, true])
        #expect(Excerpt.pieces("").isEmpty)
    }
    @Test func thePaletteFindsPlacesAndMessages() async {
        let core = await AppCore.preview(pace: .zero)
        core.start()
        _ = await eventually { core.library.loaded }
        let finder = Finder(core: core)
        #expect(finder.results(actions: [], limit: 6).map(\.section) == [.conversations])
        finder.query = "hotel"
        #expect(finder.results(actions: [], limit: 6).first?.section == .projects)
        #expect(await eventually { !finder.searching && !finder.hits.isEmpty })
        let items = finder.results(actions: [], limit: 6).flatMap(\.items)
        #expect(Set(items.map(\.id)).count == items.count)
        finder.query = ""
        #expect(finder.hits.isEmpty && !finder.searching)
    }
    @Test func aReadyMadeRequestIsReadBeforeItIsSent() async throws {
        let composer = ComposerModel(core: await AppCore.preview(pace: .zero, sample: .init()))
        composer.edited("/", caret: 1)
        #expect(await eventually { composer.suggestions.contains { if case .skill = $0.value { true } else { false } } })
        composer.edited("/semana", caret: 7)
        #expect(await eventually { composer.suggestions.first?.title == "Resumen de la semana" })
        composer.acceptHighlighted()
        #expect(composer.suggestions.isEmpty && !composer.canSend)
        composer.edited("/semana solo de ventas", caret: 22)
        #expect(await eventually { composer.canSend })
        #expect(composer.draft.text.hasPrefix("Resume lo que el equipo") && composer.draft.text.hasSuffix("\n\nsolo de ventas"))
    }
    @Test func thePlanOfAMissionWaitsInANarrowWindow() async {
        let core = await AppCore.preview(pace: .zero, sample: .init())
        core.isNarrow = true
        #expect(!core.inspectorOpen && core.sidebarOpen)
        core.toggleInspector()
        #expect(core.inspectorOpen && !core.sidebarOpen)
        core.isNarrow = false
        #expect(core.inspectorOpen)
    }
    @Test func aCardsActionStartsAConversationAndClosesTheCard() async throws {
        let core = await AppCore.preview(pace: .zero)
        core.start()
        _ = await eventually { core.library.loaded }
        let card = try #require(core.library.decisions.first), action = try #require(card.actions.first)
        core.perform(action, of: card)
        #expect(await eventually { core.library.decisions.isEmpty && core.currentChat?.messages.first?.text == action.prompt })
    }
}
