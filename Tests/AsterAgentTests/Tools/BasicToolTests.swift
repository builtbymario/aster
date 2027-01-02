@testable import AsterAgent
import AsterKit
import Foundation
import Testing

@Suite struct BasicToolTests {
    private func value(_ text: String) throws -> String { "\(try Calculator.evaluate(text).value)" }

    @Test(arguments: [("0.1 + 0.2", "0.3"), ("200 + 15%", "230"), ("200 - 10% - 5", "175"), ("50 * 10%", "5"), ("2^10", "1024"), ("-2^2", "-4"), ("2^3^2", "512"), ("2^-2", "0.25"), ("(1+2)*3", "9"), ("round(2.345, 2)", "2.35"), ("floor(-1.5)", "-2"),
                      ("max(1, 3, 2) + min(4; 5)", "7"), ("mod(-7, 3)", "2"), ("fact(5)", "120"), ("sqrt(144)", "12"), ("iva = 21%; base = 1200; base * (1 + iva)", "1452"), ("1_000 * 3", "3000"), ("1.5e3", "1500"), ("avg(1,2,4.5)", "2.5"), ("round(pmt(0.03/12, 360, 100000), 2)", "421.6"), ("99999999999999999999 + 1", "100000000000000000000"), ("8 ÷ 2 × 3", "12")])
    func calculates(_ text: String, _ expected: String) throws { #expect(try value(text) == expected) }

    @Test(arguments: ["", "1/0", "2 +", "(1", "1)", "a + 1", "1.2.3", "foo(1)", "sqrt(-1)", "10^10000", "1,5", "ln(0)", "2 3", "=", "round(1, 0.5)"]) func refusesWhatItCannotCalculate(_ text: String) {
        #expect(throws: AsterError.self) { try value(text) }
    }
    @Test func deepOrLongInputIsSafe() {
        #expect(throws: AsterError.self) { try value(String(repeating: "(", count: 4_000)) }
        #expect(throws: AsterError.self) { try value(String(repeating: "2^", count: 2_000) + "2") }
        #expect((try? value(String(repeating: "-", count: 3_999) + "1")) == "-1")
    }
    @Test func saysWhenItRounded() throws {
        #expect(try Calculator.evaluate("1/3").exact == false)
        #expect(try Calculator.evaluate("1/4").exact)
        #expect(try Calculator.evaluate("sqrt(2)").exact == false)
    }

    private var tools: [any AgentTool] { BasicTools(now: { Date(timeIntervalSince1970: 1_767_225_600) }, zone: TimeZone(identifier: "Europe/Madrid") ?? .gmt).tools }
    @Test func datesFollowTheCalendar() async throws {
        #expect(try await tools.run("date", ["operation": "now"]).text.hasPrefix("2026-01-01T01:00:00+01:00 · jueves · semana 1"))
        #expect(try await tools.run("date", ["operation": "add", "from": "2026-01-31", "amount": 1, "unit": "months"]).text.hasPrefix("2026-02-28"))
        #expect(try await tools.run("date", ["operation": "add", "from": "2026-01-02", "amount": 6, "unit": "business_days"]).text.hasPrefix("2026-01-12"))
        #expect(try await tools.run("date", ["operation": "add", "from": "2026-01-05", "amount": -1, "unit": "business_days"]).text.hasPrefix("2026-01-02"))
        // The clocks change on 29 March: a day later is the same time, 23 hours after.
        #expect(try await tools.run("date", ["operation": "add", "from": "2026-03-28T12:00", "amount": 1, "unit": "days"]).text.hasPrefix("2026-03-29T12:00:00+02:00"))
        let difference = try await tools.run("date", ["operation": "difference", "from": "2026-01-01", "to": "2026-03-01"]).text
        #expect(difference.hasPrefix("59 días naturales (0 años, 2 meses y 0 días)") && difference.contains("festivos: 42"))
        #expect(try await tools.run("date", ["operation": "convert", "from": "2026-07-01T09:00", "to_time_zone": "America/Bogota"]).text.hasPrefix("2026-07-01T02:00:00-05:00"))
    }
    @Test(arguments: ["2026-02-30", "14/03/2026", "2026-13-01", "mañana", "2026-01-01T25:00", "2026-01-01x"]) func impossibleDatesAreRefused(_ date: String) async {
        await #expect(throws: AsterError.self) { _ = try await tools.run("date", ["operation": "add", "from": .string(date), "amount": 1, "unit": "days"]) }
    }

    // MARK: Arguments

    @Test func argumentErrorsNameTheField() async {
        func message(_ arguments: JSONValue) async -> String { do { _ = try await tools.run("date", arguments); return "" } catch { return error.localizedDescription } }
        #expect(await message([:]).contains("operation"))
        #expect(await message(["operation": "borrar"]).contains("now, add, difference, convert"))
        #expect(await message(["operation": "add", "amount": "3"]).contains("amount"))
        #expect(await message(["operation": "add", "amount": 1e9]).contains("100000"))
        #expect(await message(["operation": "now", "cuando": 1]).contains("cuando"))
        #expect(await message(["operation": "now", "from": .null]).isEmpty)
    }
    @Test func everyBuiltInToolHasAPreciseSchema() async throws {
        let box = try ToolSandbox(); defer { box.remove() }
        let tools = await BuiltInTools(store: MemoryWorkspace(), files: box.access(), web: WebAccess(transport: FakeWeb([:])), search: { WebSearchClient(service: .exa, transport: FakeWeb([:])) { nil } }).tools()
        #expect(Set(tools.map(\.spec.name)).count == tools.count && tools.count == 28)
        for tool in tools {
            #expect(ToolName.isValid(tool.spec.name) && !tool.spec.description.isEmpty && !tool.describe([:]).isEmpty)
            #expect(tool.spec.parameters["additionalProperties"] == false)
            for (name, schema) in tool.spec.parameters["properties"]?.object ?? [:] { #expect(schema["description"]?.string?.isEmpty == false, "\(tool.spec.name).\(name)") }
        }
    }
}

@Suite struct WorkspaceToolTests {
    private func make(_ policy: ManagedPolicy = .init()) -> (any WorkspaceStore, [any AgentTool]) {
        let store = MemoryWorkspace()
        return (store, WorkspaceTools(store: store, managed: { policy }, zone: TimeZone(identifier: "Europe/Madrid") ?? .gmt).tools)
    }
    @Test func tasksFromStartToEnd() async throws {
        let (store, tools) = make(), project = UUID()
        _ = try await tools.run("create_task", ["title": "Enviar oferta", "due": "2026-03-14T10:30"], project: project)
        let task = try #require(try await store.tasks(project: project, includeDone: false).first)
        #expect(try await tools.run("list_tasks", [:], project: project).text.contains("vence 2026-03-14 10:30"))
        _ = try await tools.run("update_task", ["id": .string(task.id.uuidString), "done": true, "due": ""])
        let done = try #require(try await store.tasks(project: project, includeDone: true).first)
        #expect(done.done && done.due == nil && done.title == "Enviar oferta")
        await #expect(throws: AsterError.self) { _ = try await tools.run("update_task", ["id": "123", "done": true]) }
    }
    @Test func memoriesAreNotRepeatedAndCanBeForgotten() async throws {
        let (store, tools) = make()
        _ = try await tools.run("remember", ["text": "Prefiere correos cortos"]); _ = try await tools.run("remember", ["text": "prefiere correos cortos"])
        let memory = try #require(try await store.memories(project: nil).first)
        #expect(try await store.memories(project: nil).count == 1 && memory.source == .learned)
        _ = try await tools.run("remember", ["text": "Prefiere correos muy cortos", "id": .string(memory.id.uuidString)])
        #expect(try await store.memories(project: nil).map(\.text) == ["Prefiere correos muy cortos"])
        _ = try await tools.run("forget", ["id": .string(memory.id.uuidString)])
        #expect(try await store.memories(project: nil).isEmpty)
    }
    @Test func projectNotesChangeOnlyWhereAsked() async throws {
        let (store, tools) = make(), project = Project(name: "Web", instructions: "Tono cercano.")
        try await store.save(project)
        _ = try await tools.run("update_project_notes", ["text": "Lanzamiento en mayo."], project: project.id)
        _ = try await tools.run("update_project_notes", ["text": "formal", "old_text": "cercano"], project: project.id)
        #expect(try await store.projects(archived: false).first?.instructions == "Tono formal.\nLanzamiento en mayo.")
        await #expect(throws: AsterError.self) { _ = try await tools.run("update_project_notes", ["text": "x"]) }
    }
    @Test func lumiGetsOnlyTheAutonomyAllowed() async throws {
        var policy = ManagedPolicy(); policy.maximumAutonomy = .observe
        let (store, tools) = make(policy), order: JSONValue = ["title": "Facturas", "brief": "Avisar de vencidas", "when": "schedule", "time": "08:15", "weekdays": ["mon", "fri"], "autonomy": "ask"]
        _ = try await tools.run("create_responsibility", order)
        let item = try #require(try await store.responsibilities().first)
        #expect(item.autonomy == .observe && item.trigger == .schedule(hour: 8, minute: 15, weekdays: [2, 6], timeZone: "Europe/Madrid"))
        _ = try await tools.run("set_responsibility_enabled", ["id": .string(item.id.uuidString), "enabled": false])
        #expect(try await store.responsibilities().first?.enabled == false)
        await #expect(throws: AsterError.self) { _ = try await tools.run("create_responsibility", order.setting("autonomy", "act")) }
        policy.allowLumi = false
        await #expect { _ = try await make(policy).1.run("create_responsibility", order) } throws: { ($0 as? AsterError)?.code == .blockedByPolicy }
    }
    @Test func anotherConversationCountsAsOutsideText() async throws {
        let (store, tools) = make(), conversation = Conversation(title: "Reunión")
        try await store.save([ChatMessage(role: .user, parts: [.text("Hola")]), ChatMessage(role: .assistant, parts: [.reasoning("no"), .text("Qué tal")])], in: conversation)
        let text = try await tools.run("read_conversation", ["id": .string(conversation.id.uuidString)]).text
        #expect(text.contains("persona") && text.contains("Qué tal") && !text.contains("no\n"))
        #expect(tools.first { $0.spec.name == "read_conversation" }?.returnsExternalContent == true)
    }
}

@Suite struct ToolRegistryTests {
    private struct Source: ToolProviding {
        var list: [any AgentTool]
        init(_ names: [String], _ description: String = "x") { list = names.map { name in LocalTool(name, description, effect: .readLocal, title: { _ in name }) { _, _ in ToolOutput(name) } } }
        func tools() async -> [any AgentTool] { list }
    }
    @Test func theFirstSourceKeepsAName() async {
        let registry = ToolRegistry(core: [Source(["a", "b"], "mía")], extra: [Source(["b", "c", "mal nombre", "find_tools"], "otra")])
        let tools = await registry.tools()
        #expect(tools.map(\.spec.name) == ["a", "b", "c"] && tools[1].spec.description == "mía")
    }
    @Test func manyToolsWaitUntilFound() async throws {
        let extra = (0..<100).map { "linear_\($0)" } + ["notion_create_page", "notion_search"]
        let registry = ToolRegistry(core: [Source(["a", "create_responsibility"])], extra: [Source(extra)], limit: 20), conversation = UUID()
        var tools = await registry.tools(feature: "chat", conversation: conversation)
        #expect(tools.map(\.spec.name) == ["a", "create_responsibility", "find_tools"])
        #expect(try await tools.run("find_tools", ["query": "crear página en Notion"]).text.contains("notion_create_page"))
        tools = await registry.tools(feature: "chat", conversation: conversation)
        #expect(tools.map(\.spec.name).suffix(2) == ["notion_create_page", "notion_search"])
        #expect(await registry.tools(feature: "chat", conversation: UUID()).count == 3)
        #expect(await registry.tools(feature: "lumi", conversation: UUID()).map(\.spec.name) == ["a", "find_tools"])
        #expect(await ToolRegistry(core: [Source(["a"])], extra: [Source(extra)], limit: 200).tools(feature: "chat", conversation: conversation).count == 103)
    }
    @Test func namesFitEveryProvider() {
        let long = ToolName.make("servidor", String(repeating: "x", count: 100)), other = ToolName.make("servidor", String(repeating: "x", count: 101))
        #expect(ToolName.isValid(long) && ToolName.isValid(other) && long != other)
        #expect(ToolName.make("notion", "create_page") == "notion_create_page")
        #expect(ToolName.make("x", "a.b") != ToolName.make("x", "a/b"))
    }
}
