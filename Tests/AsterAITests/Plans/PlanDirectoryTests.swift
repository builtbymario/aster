import AsterKit
import Foundation
import Testing
@testable import AsterAI

private struct Setup {
    let folder: ProgramFolder
    let plans: Plans
    let connections: ConnectionStore
    let directory: PlanDirectory
    let secrets = MemorySecrets()
    init(_ transport: ScriptedTransport = ScriptedTransport([])) throws {
        folder = try ProgramFolder()
        plans = Plans(folder.configuration())
        let factory = ProviderFactory(transport: transport, secrets: secrets)
        plans.register(in: factory)
        connections = ConnectionStore(storage: ModelStorage(), factory: factory)
        directory = PlanDirectory(connections: connections, plans: plans)
    }
    func entry(_ id: String) async throws -> PlanEntry { try #require(await directory.entries().first { $0.id == id }) }
}
/// An agent that knows one account, kept in the file `account`.
private let agent = #"""
while IFS= read -r line; do
  id=$(printf '%s' "$line" | sed 's/.*"id":\([0-9]*\).*/\1/')
  case "$line" in
  *'"method":"initialize"'*) echo '{"jsonrpc":"2.0","id":'"$id"',"result":{"protocolVersion":1}}';;
  *'"method":"session/new"'*) if [ -e "$HOME/account" ]; then echo '{"jsonrpc":"2.0","id":'"$id"',"result":{"sessionId":"s"}}'; else echo '{"jsonrpc":"2.0","id":'"$id"',"error":{"code":-32000,"message":"Authentication required"}}'; fi;;
  esac
done
"""#

@Suite struct PlanDirectoryTests {
    @Test func presetsAreCompleteAndDistinct() async throws {
        let setup = try Setup()
        let entries = await setup.directory.entries()
        #expect(Set(entries.map(\.id)).count == entries.count && entries.count == 1 + AgentPlan.all.count + KeyPlan.all.count + ForbiddenPlan.all.count)
        #expect(entries.allSatisfy { $0.policy?.scheme == "https" && !$0.note.isEmpty && !$0.name.isEmpty })
        for plan in AgentPlan.all { #expect(setup.connections.factory.preset(plan.id)?.kind == .plan) }
        let known = Set(setup.connections.factory.presets.map(\.id))
        #expect(ForbiddenPlan.all.allSatisfy { $0.alternative.map(known.contains) ?? true } && KeyPlan.all.allSatisfy { known.contains($0.preset) })
    }
    @Test func claudePlansAreExplainedAndNeverOffered() async throws {
        let setup = try Setup(), claude = try await setup.entry("claude-plan")
        #expect(claude.status == .notAllowed && claude.action == .useInstead(preset: "anthropic") && claude.policy?.host == "code.claude.com")
        #expect(setup.connections.factory.preset("claude-plan") == nil)
        #expect(await errorCode { _ = try await setup.directory.connect("claude-plan") } == .unsupported)
    }
    @Test func guidesFromInstallingToReady() async throws {
        let setup = try Setup()
        #expect(try await setup.entry("copilot").status == .needsInstall)
        let path = try setup.folder.program("copilot", agent)
        #expect(try await setup.entry("copilot").status == .installed)
        #expect(await errorCode { _ = try await setup.directory.connect("copilot") } == .unauthorized)
        let waiting = try await setup.entry("copilot")
        #expect(waiting.status == .needsSignIn && waiting.action == .terminal(path + " login"))
        #expect(try await setup.connections.all().isEmpty)
        try Data().write(to: setup.folder.url.appendingPathComponent("account"))
        let connection = try await setup.directory.connect("copilot")
        let ready = try await setup.entry("copilot")
        #expect(ready.status == .ready && ready.action == nil && ready.connection == connection.id)
        #expect(try await setup.directory.connect("copilot").id == connection.id)
        #expect(try await setup.directory.disconnect(connection: connection.id))
        #expect(try await setup.entry("copilot").status == .installed)
    }
    @Test func quotesTheCommandToSignIn() async throws {
        let setup = try Setup()
        let folder = setup.folder.url.appendingPathComponent("it's mine")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = try setup.folder.program("../it's mine/kimi", agent)
        var connection = Connection(preset: try #require(setup.connections.factory.preset("kimi-cli")))
        connection.fields[AgentPlan.executableField] = path
        _ = try await setup.connections.add(connection)
        #expect(try await setup.directory.check("kimi-cli")?.action == .terminal("'" + path.replacingOccurrences(of: "'", with: "'\\''") + "' login"))
    }
    @Test func backgroundUseNeedsPermission() async throws {
        let setup = try Setup()
        try setup.folder.program("copilot", agent)
        try Data().write(to: setup.folder.url.appendingPathComponent("account"))
        let connection = try await setup.directory.connect("copilot")
        #expect(try await setup.connections.provider(connection.id).refusal(for: UsageContext(feature: "lumi")) != nil)
        #expect(try await setup.connections.provider(connection.id).refusal(for: UsageContext(feature: "chat")) == nil)
        try await setup.directory.setBackground(true, connection: connection.id)
        #expect(try await setup.connections.provider(connection.id).refusal(for: UsageContext(feature: "lumi")) == nil)
        #expect(try await setup.entry("copilot").allowsBackground)
    }
    @Test func interactivePlansOnlyAnswerInTheChat() async throws {
        let setup = try Setup()
        try setup.folder.program("agy", agent)
        try Data().write(to: setup.folder.url.appendingPathComponent("account"))
        let connection = try await setup.directory.connect("antigravity")
        try await setup.directory.setBackground(true, connection: connection.id)
        let provider = try await setup.connections.provider(connection.id)
        #expect(provider.refusal(for: UsageContext(feature: "lumi")) != nil && provider.refusal(for: UsageContext(feature: "chat")) == nil)
        let key = try await setup.connections.add(Connection(preset: try #require(setup.connections.factory.preset("minimax-plan"))), key: "k")
        #expect(try await setup.connections.provider(key.id).refusal(for: UsageContext(feature: "lumi")) != nil)
        #expect(try await setup.entry("minimax-plan").status == .ready)
    }
    @Test func aSignedOutChatGPTAsksToSignIn() async throws {
        let setup = try Setup(), entry = try await setup.entry("chatgpt")
        #expect(entry.status == .needsSignIn && entry.action == .connect && entry.manage?.absoluteString == ChatGPT.usagePage)
    }
}
