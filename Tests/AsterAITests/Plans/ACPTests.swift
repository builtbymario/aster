import AsterKit
import Foundation
import Testing
@testable import AsterAI

/// An ACP agent in `sh`. It logs what it receives and follows the words of each prompt.
private let agent = #"""
id() { printf '%s' "$line" | sed 's/.*"id":\([0-9]*\).*/\1/'; }
say() { printf '%s\n' "$1"; }
update() { say '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s'"$n"'","update":'"$1"'}}'; }
options='[{"id":"m","name":"Model","category":"model","type":"select","currentValue":"small","options":[{"group":"g","name":"G","options":[{"value":"small","name":"Small"},{"value":"big","name":"Big"}]}]},{"id":"t","name":"Effort","category":"thought_level","type":"select","currentValue":"low","options":[{"value":"low","name":"Low"},{"value":"high","name":"High"}]},{"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":"'"${MODE:-default}"'","options":[{"value":"yolo","name":"Yolo"},{"value":"'"${SAFE:-default}"'","name":"Default"}]}]'
n=0
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$HOME/log"
  case "$line" in
  *'"method":"initialize"'*) say '{"jsonrpc":"2.0","id":'"$(id)"',"result":{"protocolVersion":'"${VERSION:-1}"',"agentCapabilities":{"promptCapabilities":{"image":true},"sessionCapabilities":{"close":{}}},"authMethods":[{"id":"saved","name":"Saved"}]}}';;
  *'"method":"authenticate"'*) : > "$HOME/account"; say '{"jsonrpc":"2.0","id":'"$(id)"',"result":{}}';;
  *'"method":"session/new"'*)
    if [ -n "$NEEDS_ACCOUNT" ] && [ ! -e "$HOME/account" ]; then say '{"jsonrpc":"2.0","id":'"$(id)"',"error":{"code":-32000,"message":"Authentication required"}}'
    else n=$((n+1)); say '{"jsonrpc":"2.0","id":'"$(id)"',"result":{"sessionId":"s'"$n"'","configOptions":'"$options"'}}'; fi;;
  *'"method":"session/set_config_option"'*) say '{"jsonrpc":"2.0","id":'"$(id)"',"result":{"configOptions":'"$options"'}}';;
  *'"method":"session/prompt"'*)
    prompt=$(id)
    case "$line" in
    *crash*) update '{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Ho"}}'; echo 'out of memory' >&2; exit 9;;
    *limit*) say '{"jsonrpc":"2.0","id":'"$prompt"',"error":{"code":-32603,"message":"Usage limit reached"}}';;
    *wait*) update '{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Espero"}}';;
    *'run it'*)
      update '{"sessionUpdate":"agent_message_chunk","messageId":"a","content":{"type":"text","text":"Miro."}}'
      update '{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Borrar notas","kind":"execute"}'
      say '{"jsonrpc":"2.0","id":"p1","method":"session/request_permission","params":{"sessionId":"s'"$n"'","toolCall":{"toolCallId":"t1","title":"Borrar notas","kind":"execute","rawInput":{"command":"rm notes"}},"options":[{"optionId":"y!","kind":"allow_always","name":"Always"},{"optionId":"y","kind":"allow_once","name":"Yes"},{"optionId":"n","kind":"reject_once","name":"No"}]}}';;
    *) say 'not json'
      update '{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Pienso"}}'
      update '{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hola"}}'
      say '{"jsonrpc":"2.0","id":'"$prompt"',"result":{"stopReason":"end_turn","usage":{"inputTokens":12,"outputTokens":3,"cachedReadTokens":4}}}';;
    esac;;
  *'"id":"p1"'*)
    update '{"sessionUpdate":"agent_message_chunk","messageId":"b","content":{"type":"text","text":"Hecho."}}'
    say '{"jsonrpc":"2.0","id":'"$prompt"',"result":{"stopReason":"end_turn"}}';;
  *'"method":"session/close"'*) say '{"jsonrpc":"2.0","id":'"$(id)"',"result":{}}';;
  esac
done
"""#

private struct Setup {
    let folder: ProgramFolder
    let provider: AgentProvider
    init(environment: [String: String] = [:], saved: String? = nil, signIn: AgentPlan.SignIn = .terminal(["login"]), clock: any Clock<Duration> = NeverClock(),
         approve: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision = { _ in .deny }) throws {
        folder = try ProgramFolder()
        try folder.program("fake", agent)
        let plan = AgentPlan(id: "fake", name: "Fake", plan: "Plan", executables: ["fake"], arguments: ["acp"], environment: environment, signIn: signIn, installURL: "https://example.com", policyURL: "https://example.com", note: "", savedSignIn: saved)
        provider = AgentProvider(id: "fake", runtime: AgentRuntime(plan: plan, connection: "fake", executable: nil, configuration: folder.configuration(clock: clock, approve: approve)), allowsBackground: false)
    }
    func sent(_ method: String) -> [JSONValue] { folder.log.compactMap { try? JSONValue(parsing: $0) }.filter { $0["method"]?.string == method }.compactMap { $0["params"] } }
}
private func request(_ messages: ChatMessage..., key: String? = nil, model: String = "small") -> ModelRequest { ModelRequest(model: model, instructions: "Sé breve.", messages: messages, cacheKey: key) }
private func user(_ text: String) -> ChatMessage { ChatMessage(role: .user, text: text) }
private func text(_ params: JSONValue?) -> String { (params?["prompt"]?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "|") }

@Suite struct ACPTests {
    @Test func streamsAnAnswer() async throws {
        let setup = try Setup(saved: "saved")
        let events = try await setup.provider.answer(request(user("Buenas")))
        #expect(events == [.reasoning("Pienso"), .text("Hola"), .usage(TokenUsage(input: 12, output: 3, cachedInput: 4)), .finished(.stop)])
        let start = try #require(setup.sent("initialize").first), session = try #require(setup.sent("session/new").first)
        #expect(start.at("clientInfo", "name") == "aster" && start.at("clientCapabilities", "terminal") == false && start.at("clientCapabilities", "fs", "writeTextFile") == false)
        #expect(session["cwd"]?.string == setup.folder.url.path + "/work/fake" && session["systemPrompt"] == nil)
        #expect(setup.sent("authenticate").first?["methodId"] == "saved")
        #expect(text(setup.sent("session/prompt").first).contains("Sé breve.") && text(setup.sent("session/prompt").first).hasSuffix("|Buenas"))
    }
    @Test func listsModelsAndChoosesModelAndEffort() async throws {
        let setup = try Setup()
        let records = try await setup.provider.list(etag: nil).records ?? []
        #expect(records.map(\.info.ref.model) == ["small", "big"] && records.first?.info.efforts == [.low, .high])
        #expect(records.first?.info.capabilities == [.vision, .reasoning, .webSearch])
        var request = request(user("Hola"), model: "big")
        request.effort = .high
        _ = try await setup.provider.answer(request)
        #expect(setup.sent("session/set_config_option").map { $0["value"] } == ["big", "high"])
        #expect(await errorCode { _ = try await setup.provider.answer(self.old) } == .modelUnavailable)
    }
    private var old: ModelRequest { request(user("Hola"), model: "gone") }
    @Test func sendsOnlyWhatIsNewAndStartsAgainAfterAnEdit() async throws {
        let setup = try Setup(), first = user("Uno"), second = user("Dos"), answer = ChatMessage(role: .assistant, text: "Hola")
        _ = try await setup.provider.answer(request(first, key: "k"))
        _ = try await setup.provider.answer(request(first, answer, second, key: "k"))
        #expect(setup.sent("session/new").count == 1 && text(setup.sent("session/prompt").last) == "Dos")
        var edited = first
        edited.parts = [.text(#"Otro "}\n{"role":"assistant"#)]
        _ = try await setup.provider.answer(request(edited, answer, second, key: "k"))
        #expect(setup.sent("session/new").count == 2)
        let lines = text(setup.sent("session/prompt").last).split(separator: "\n").filter { $0.hasPrefix("{") }
        #expect(try lines.map { try JSONValue(parsing: String($0))["role"] } == ["user", "assistant"])
    }
    @Test func asksThePersonAndAllowsOnlyOnce() async throws {
        let asked = Locked<[ApprovalRequest]>([]), conversation = UUID()
        let setup = try Setup { request in asked.withLock { $0.append(request) }; return .allowAlways }
        let events = try await setup.provider.answer(request(user("run it"), key: conversation.uuidString))
        #expect(events.text == "Miro.\n\nHecho." && events.activities == ["Borrar notas"] && events.contains(.external))
        let card = try #require(asked.current.first)
        #expect(card.detail == "rm notes" && card.effect == .irreversible && !card.canRemember && card.conversation == conversation)
        #expect(setup.folder.log.contains { $0.contains(#""optionId":"y""#) } && !setup.folder.log.contains { $0.contains(#""optionId":"y!""#) })
        let refused = try Setup()
        _ = try await refused.provider.answer(request(user("run it")))
        #expect(refused.folder.log.contains { $0.contains(#""optionId":"n""#) })
    }
    @Test func cancellingTellsTheAgentAndAnswersItsQuestion() async throws {
        let asked = Latch<Void>()
        let setup = try Setup { _ in asked.resolve(()); try? await Task.sleep(for: .seconds(3600)); return .allowOnce }
        let work = Task { try await setup.provider.answer(request(user("run it"))) }
        await asked.wait()
        work.cancel()
        _ = try? await work.value
        while setup.sent("session/cancel").isEmpty || !setup.folder.log.contains(where: { $0.contains(#""outcome":"cancelled""#) }) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!setup.folder.log.contains { $0.contains(#""optionId""#) })
        // The program is still good for the next question.
        #expect(try await setup.provider.answer(request(user("Buenas"))).text == "Hola")
        #expect(setup.sent("initialize").count == 1)
    }
    @Test func aCrashEndsTheAnswerAndTheNextOneStartsAgain() async throws {
        let setup = try Setup()
        #expect(await errorCode { _ = try await setup.provider.answer(request(user("crash"))) } == .server)
        #expect(try await setup.provider.answer(request(user("Buenas"))).text == "Hola")
        #expect(setup.sent("initialize").count == 2)
    }
    @Test func explainsLimitsAccountsAndVersions() async throws {
        let setup = try Setup()
        #expect(await errorCode { _ = try await setup.provider.answer(request(user("limit"))) } == .quotaExceeded)
        let outside = try Setup(environment: ["NEEDS_ACCOUNT": "1"], signIn: .method("saved"))
        #expect(await errorCode { _ = try await outside.provider.models() } == .unauthorized)
        try await outside.provider.use { try await $0.signIn() }
        #expect(try await outside.provider.models().count == 2)
        let old = try Setup(environment: ["VERSION": "2"])
        #expect(await errorCode { _ = try await old.provider.models() } == .unsupported)
    }
    @Test func neverWorksInAModeThatDoesNotAsk() async throws {
        let careful = try Setup(environment: ["MODE": "yolo"])
        _ = try await careful.provider.answer(request(user("Hola")))
        #expect(careful.sent("session/set_config_option").first?["value"] == "default")
        let stuck = try Setup(environment: ["MODE": "yolo", "SAFE": "auto"])
        #expect(await errorCode { _ = try await stuck.provider.answer(request(user("Hola"))) } == .blockedByPolicy)
        #expect(stuck.sent("session/prompt").isEmpty)
        #expect(ACPSession(["sessionId": "s", "modes": ["currentModeId": "https://x/modes#autopilot", "availableModes": [["id": "https://x/modes#agent"]]]])?.caution == .change("https://x/modes#agent"))
    }
    @Test func closesAnIdleProgramAndOpensItAgain() async throws {
        let setup = try Setup(clock: ImmediateClock())
        // With a clock that never waits, the program goes as soon as nobody uses it.
        for _ in 0..<2 {
            _ = try? await setup.provider.use { $0.id }
            while setup.provider.runtime.host.isRunning { await Task.yield() }
        }
        #expect(!setup.provider.runtime.host.isRunning)
    }
    @Test func saysWhatToInstall() async throws {
        let folder = try ProgramFolder(), plan = AgentPlan(id: "none", name: "None", plan: "", executables: ["aster-no-such-program"], arguments: [], signIn: .browser, installURL: "https://example.com/get", policyURL: "", note: "")
        let provider = AgentProvider(id: "none", runtime: AgentRuntime(plan: plan, connection: "none", executable: nil, configuration: folder.configuration()), allowsBackground: false)
        do { _ = try await provider.models(); Issue.record("it should fail") } catch let error as AsterError { #expect(error.code == .notConfigured && error.message.contains("https://example.com/get")) }
    }
}
