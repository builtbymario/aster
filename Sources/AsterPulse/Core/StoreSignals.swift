import AsterKit
import Foundation

/// Aster's own tasks and finished missions as signals. They come from the store's changes, so they need nothing from the Mac.
struct TaskSignal: SignalSource {
    let store: any WorkspaceStore
    var kind: SignalKind { .tasks }
    func changes() -> AsyncStream<Void> { store.changes().only { $0 == .tasks } }
    func items(since: Date?) async throws -> [SignalItem] {
        try await store.tasks(project: nil, includeDone: false).map { SignalItem(id: $0.id.uuidString, kind: .tasks, title: $0.title, detail: $0.notes, date: $0.due) }
    }
}

struct MissionSignal: SignalSource {
    let store: any WorkspaceStore
    var kind: SignalKind { .missionFinished }
    func changes() -> AsyncStream<Void> { store.changes().only { if case .run = $0 { true } else { false } } }
    func items(since: Date?) async throws -> [SignalItem] {
        try await store.runs(feature: "mission", limit: 50, before: nil).compactMap { run in
            guard let ended = run.ended, ended >= since ?? .distantPast, [.completed, .failed].contains(run.status) else { return nil }
            return SignalItem(id: run.id.uuidString, kind: .missionFinished, title: run.title, detail: (run.status == .failed ? L("Ha fallado.") + " " : "") + run.summary, date: ended)
        }
    }
}

extension AsyncStream where Element == StoreChange {
    func only(_ matches: @escaping @Sendable (StoreChange) -> Bool) -> AsyncStream<Void> {
        AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { for await change in self where matches(change) { continuation.yield() }; continuation.finish() }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
