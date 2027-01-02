import AsterKit
import Foundation
import Testing
@testable import AsterAI

/// A Codex app server in `sh`, with the messages of the real one (0.180.0).
private let server = #"""
id() { printf '%s' "$line" | sed 's/.*"id":\([0-9]*\).*/\1/'; }
say() { printf '%s\n' "$1"; }
note() { say '{"method":"'"$1"'","params":'"$2"'}'; }
item() { note "$1" '{"threadId":"t1","turnId":"u","itemId":"'"$2"'",'"$3"'}'; }
done_() { note turn/completed '{"threadId":"t1","turn":{"id":"u","status":"'"$1"'","error":'"${2:-null}"'}}'; }
tokens() { note thread/tokenUsage/updated '{"threadId":"t1","turnId":"u","tokenUsage":{"total":{"inputTokens":'"$1"',"cachedInputTokens":2,"outputTokens":'"$2"'}}}'; }
limits='{"planType":"plus","primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1790000000},"secondary":{"usedPercent":130,"windowDurationMins":10080}}'
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$HOME/log"
  ok() { say '{"id":'"$(id)"',"result":'"$1"'}'; }
  case "$line" in
  *'"method":"initialize"'*) ok '{"userAgent":"codex"}';;
  *'"method":"account/read"'*)
    if [ -e "$HOME/key" ]; then ok '{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}'
    elif [ -e "$HOME/account" ]; then ok '{"account":{"type":"chatgpt","planType":"plus"},"requiresOpenaiAuth":true}'
    else ok '{"account":null,"requiresOpenaiAuth":true}'; fi;;
  *'"method":"account/login/start"'*)
    : > "$HOME/account"
    note account/login/completed '{"loginId":"l1","success":true}'
    ok '{"type":"chatgpt","loginId":"l1","authUrl":"https://auth.openai.com/x"}';;
  *'"method":"account/rateLimits/read"'*) ok '{"rateLimits":'"$limits"'}';;
  # The order of the fields changes, so the second page is told apart first.
  *'"cursor"'*) ok '{"data":[{"id":"b","model":"mini","displayName":"Mini","hidden":false,"inputModalities":["text"],"supportedReasoningEfforts":[]},{"id":"c","model":"secret","hidden":true}],"nextCursor":null}';;
  *'"method":"model/list"'*) ok '{"data":[{"id":"a","model":"large","displayName":"Large","hidden":false,"supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"xhigh"}]}],"nextCursor":"2"}';;
  *'"method":"thread/start"'*) ok '{"thread":{"id":"t1"}}';;
  *'"method":"turn/start"'*)
    case "$line" in
    *limit*) ok '{"turn":{"id":"u"}}'; done_ failed '{"message":"Limit","codexErrorInfo":"usageLimitExceeded"}';;
    *expired*) ok '{"turn":{"id":"u"}}'; done_ failed '{"message":"x","codexErrorInfo":{"httpConnectionFailed":{"httpStatusCode":401}}}';;
    *wait*) ok '{"turn":{"id":"u"}}'; item item/agentMessage/delta a '"delta":"Espero"';;
    *'run it'*) ok '{"turn":{"id":"u"}}'
      note item/started '{"threadId":"t1","turnId":"u","item":{"type":"commandExecution","command":"rm notes"}}'
      say '{"id":90,"method":"item/permissions/requestApproval","params":{"threadId":"t1"}}'
      say '{"id":91,"method":"item/commandExecution/requestApproval","params":{"threadId":"t1","command":"rm notes","cwd":"/work"}}';;
    *) item item/agentMessage/delta a '"delta":"Ho"'
      ok '{"turn":{"id":"u"}}'
      item item/reasoning/summaryTextDelta r '"delta":"Pienso"'
      item item/agentMessage/delta a '"delta":"la"'
      turns=$((turns+1)); tokens $((turns*10)) $((turns*3))
      note account/rateLimits/updated '{"rateLimits":'"$limits"'}'
      done_ completed;;
    esac;;
  *'"id":91'*) item item/agentMessage/delta b '"delta":"Hecho."'; done_ completed;;
  *'"method":"thread/unsubscribe"'*|*'"method":"turn/interrupt"'*) ok '{}';;
  esac
done
"""#

private struct Setup {
    let folder: ProgramFolder
    let configuration: PlanConfiguration
    let provider: AgentProvider
    let opened = Locked<[URL]>([])
    init(signedIn: Bool = true, approve: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision = { _ in .deny }) throws {
        folder = try ProgramFolder()
        try folder.program("codex", server)
        if signedIn { try Data().write(to: folder.url.appendingPathComponent("account")) }
        let opened = opened
        configuration = folder.configuration(openURL: { url in opened.withLock { $0.append(url) }; return true }, approve: approve)
        provider = AgentProvider(id: "codex", runtime: AgentRuntime(plan: .codex, connection: "codex", executable: nil, configuration: configuration), allowsBackground: false)
    }
    func sent(_ method: String) -> [JSONValue] { folder.log.compactMap { try? JSONValue(parsing: $0) }.filter { $0["method"]?.string == method } }
}
private func request(_ messages: ChatMessage..., key: String? = nil) -> ModelRequest { ModelRequest(model: "large", instructions: "Sé breve.", messages: messages, cacheKey: key) }
private func user(_ text: String) -> ChatMessage { ChatMessage(role: .user, text: text) }

@Suite struct CodexTests {
    @Test func streamsTurnsOfOneThread() async throws {
        let setup = try Setup(), first = user("Uno")
        var request = request(first, key: "k")
        request.webSearch = true; request.effort = .low
        let events = try await setup.provider.answer(request)
        #expect(events.text == "Hola" && events.contains(.reasoning("Pienso")) && events.last == .finished(.stop))
        #expect(events.usage?.input == 10)
        request.messages += [ChatMessage(role: .assistant, text: "Hola"), user("Dos")]
        let second = try await setup.provider.answer(request)
        // Codex counts the whole thread; Aster records each turn once.
        #expect(second.usage.map { [$0.input, $0.output, $0.cachedInput] } == [10, 3, 0])
        let start = try #require(setup.sent("thread/start").first?["params"])
        #expect(setup.sent("thread/start").count == 1 && start["sandbox"] == "read-only" && start["approvalPolicy"] == "on-request" && start["ephemeral"] == true)
        #expect(start.at("config", "web_search") == "live" && start["developerInstructions"] == "Sé breve.")
        let turns = setup.sent("turn/start").compactMap { $0["params"] }
        #expect(turns.first?["effort"] == "low" && turns.last?["input"] == [["type": "text", "text": "Dos"]])
        #expect(setup.sent("initialize").first?["jsonrpc"] == nil && setup.sent("initialized").count == 1)
    }
    @Test func listsModelsAndLimits() async throws {
        let setup = try Setup()
        let records = try await setup.provider.list(etag: nil).records ?? []
        #expect(records.map(\.info.ref.model) == ["large", "mini"] && records.first?.info.name == "Large")
        #expect(records.first?.info.capabilities.contains(.vision) == true && records.last?.info.capabilities.contains(.vision) == false)
        #expect(!records.contains { $0.info.capabilities.contains(.tools) })
        let quota = try #require(try await setup.provider.quota())
        #expect(quota.plan == "Plus" && quota.windows.map(\.used) == [0.25, 1] && quota.windows.first?.resets == Date(timeIntervalSince1970: 1_790_000_000))
    }
    @Test func withoutAnAccountNothingIsOffered() async throws {
        let setup = try Setup(signedIn: false)
        #expect(await errorCode { _ = try await setup.provider.models() } == .unauthorized)
        try await setup.provider.use { try await $0.signIn() }
        #expect(setup.opened.current.map(\.absoluteString) == ["https://auth.openai.com/x"])
        #expect(try await setup.provider.models().count == 2)
    }
    @Test func anAPIKeyHasNoPlanLimits() async throws {
        let setup = try Setup()
        try Data().write(to: setup.folder.url.appendingPathComponent("key"))
        #expect(try await setup.provider.quota() == nil)
        #expect(try await setup.provider.use { try await $0.account() }.usesKey)
    }
    @Test func asksForEachCommandAndNeverWidensPermissions() async throws {
        let asked = Locked<[ApprovalRequest]>([])
        let setup = try Setup { request in asked.withLock { $0.append(request) }; return .allowOnce }
        let events = try await setup.provider.answer(request(user("run it")))
        #expect(events.text == "Hecho." && events.contains(.external))
        #expect(asked.current.count == 1 && asked.current.first?.detail.contains("rm notes") == true && asked.current.first?.canRemember == false)
        let answers = setup.folder.log.compactMap { try? JSONValue(parsing: $0) }
        #expect(answers.first { $0["id"] == 90 }?["result"] == ["permissions": [:]] && answers.first { $0["id"] == 91 }?["result"] == ["decision": "accept"])
        let careful = try Setup()
        _ = try await careful.provider.answer(request(user("run it")))
        #expect(careful.folder.log.contains { $0.contains(#""decision":"decline""#) })
    }
    @Test func explainsFailedTurns() async throws {
        let setup = try Setup()
        #expect(await errorCode { _ = try await setup.provider.answer(request(user("limit"))) } == .quotaExceeded)
        #expect(await errorCode { _ = try await setup.provider.answer(request(user("expired"))) } == .unauthorized)
    }
    @Test func cancellingInterruptsTheTurn() async throws {
        let setup = try Setup(), started = Latch<Void>()
        let work = Task { for try await event in setup.provider.stream(request(user("wait"))) { if case .text = event { started.resolve(()) } } }
        await started.wait()
        work.cancel()
        _ = try? await work.value
        while setup.sent("turn/interrupt").isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(setup.sent("turn/interrupt").first?.at("params", "turnId") == "u")
        #expect(try await setup.provider.answer(request(user("Uno"))).text == "Hola")
    }
}
