import AsterAgent
import AsterKit
import AsterPulse
import Foundation

/// Lumi's own conversation, wherever it is typed from: each turn carries who she is and what she looks after.
nonisolated struct LumiTurns: AgentRunning {
    let agent: AgentEngine, lumi: Lumi, store: any WorkspaceStore

    func run(_ turn: AgentTurn) -> AsyncThrowingStream<AgentEvent, Error> {
        guard turn.feature == "chat", let message = turn.message else { return agent.run(turn) }
        return AsyncThrowingStream { feed in
            let work = Task {
                do {
                    var turn = turn
                    if try await store.conversation(turn.conversation)?.kind == .lumi {
                        let hers = try await lumi.turn(for: message, route: turn.route, effort: turn.effort)
                        turn.message = hers.message
                        turn.instructions = [hers.instructions, turn.instructions].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    }
                    for try await event in agent.run(turn) { feed.yield(event) }
                    feed.finish()
                } catch { feed.finish(throwing: error) }
            }
            feed.onTermination = { if case .cancelled = $0 { work.cancel() } }
        }
    }
    func stop(conversation: UUID) async { await agent.stop(conversation: conversation) }
}
